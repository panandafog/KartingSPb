import ActivityKit
import AVFoundation
import KartingCore
import SwiftUI
import WidgetKit
import XCTest
@testable import Karting

final class WidgetIntegrationTests: XCTestCase {
    @MainActor
    func testCompactRaceActivityWithShippedTranslations() throws {
        typealias State = RaceActivityAttributes.ContentState
        let waiting = RaceActivitySnapshot(waitingAt: .premium).state
        let live = State(kart: "17", position: 2, best: "32.605", remaining: 5, laps: 9, finished: false)
        var friend = live
        friend.driverName = "Alex Very Long Driver Name"
        var offline = live
        offline.disconnected = true
        var expired = live
        expired.updatedAt = .now.addingTimeInterval(-120)
        let samples: [(String, State)] = [
            ("waiting", waiting), ("live", live), ("friend", friend), ("offline", offline), ("stale", expired),
            ("grid", .init(kart: "7", position: 12, best: nil, remaining: 15, laps: 0, finished: false)),
            ("partial", .init(kart: nil, position: nil, best: nil, remaining: nil, laps: nil, finished: false)),
            ("finish", .init(kart: "103", position: 12, best: "1:03.125", remaining: 0, laps: 5, finished: true))
        ]
        for language in ["ru", "en"] {
            let url = try XCTUnwrap(Bundle.main.builtInPlugInsURL).appendingPathComponent("RaceWidget.appex/\(language).lproj")
            let strings = try XCTUnwrap(Bundle(url: url))
            for key in ["Kart", "Position", "On track", "Finish", "Waiting for race", "Disconnected", "Outdated", "Laps left", "Remaining"] {
                XCTAssertNotEqual(strings.localizedString(forKey: key, value: "missing", table: nil), "missing")
            }
            for (name, state) in samples {
                for width: CGFloat in [140, 180] {
                    let size = CGSize(width: width, height: width == 140 ? 50 : 64)
                    let club = language == "ru" ? "Пит-Стоп Нарвская" : "PitStop Narvskaya"
                    let shortClub = language == "ru" ? "Нарвская" : "Narvskaya"
                    let view = CompactRaceActivity(club: club, state: state, stale: name == "stale", shortClub: shortClub, strings: strings)
                        .background(Color.black).environment(\.colorScheme, .dark).environment(\.locale, Locale(identifier: language))
                    let renderer = ImageRenderer(content: view)
                    renderer.proposedSize = .init(size)
                    renderer.scale = 3
                    let image = try XCTUnwrap(renderer.uiImage)
                    XCTAssertEqual(image.size, size)
                    let file = XCTAttachment(image: image)
                    file.name = "watch-\(language)-\(name)-\(Int(width))"
                    file.lifetime = .keepAlways
                    add(file)
                }
            }
        }
    }

    @MainActor
    func testCompactAndWideWidgetsWithShippedTranslations() throws {
        let linked = ClubWidgetStats(club: "PitStop Narvskaya", best: "32.605", races: "46", wins: "8", linked: true)
        let primo = ClubWidgetStats(club: "Primo Karting", best: "1:03.125", races: "15", laps: "321",
                                    lastSession: true, linked: true)
        for language in ["ru", "en"] {
            let url = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
                .appendingPathComponent("RaceWidget.appex/\(language).lproj")
            let strings = try XCTUnwrap(Bundle(url: url))
            for key in ["Best lap", "Last race best", "Races", "Wins", "Laps", "Set up your profile in the app"] {
                XCTAssertNotEqual(strings.localizedString(forKey: key, value: "missing", table: nil), "missing")
            }
            let cases: [(String, ClubWidgetStats?)] = [
                ("pit", linked), ("primo", primo), ("empty", ClubWidgetStats(club: "Drive")),
                ("no-results", ClubWidgetStats(club: "Drive", linked: true)), ("first-launch", nil)
            ]
            for (name, stats) in cases {
                for width in [155, 329] {
                    let widget = ClubStatsView(family: width == 155 ? .systemSmall : .systemMedium, stats: stats, strings: strings)
                    try checkAppearance(widget, size: CGSize(width: CGFloat(width), height: 155),
                                        language: language, name: "\(name)-\(width)")
                }
            }
        }
    }

    func testRaceHistoryIsBoundedAndDoesNotExposeTheAccount() throws {
        let profile = ActivityBoxProfile(personId: "private-pilot", allowEdit: false, alias: "private-alias", firstName: nil,
                                         name: nil, bestTime: "32.120", finishedRaces: 10, firstPlaces: 2, secondPlaces: 0,
                                         thirdPlaces: 1, memberSince: nil, latestRace: nil, memberships: nil)
        let history = (0 ... 9).map { index in
            ActivityBoxRaceSummary(id: "private-race-\(index)", name: nil, date: "2026-05-06T0\(index):30:00Z",
                                   bestTime: nil, bestTimeMs: String(32000 + index), finishPosition: 2, winner: nil, winnerPersonID: nil)
        }
        let stats = ClubWidgetStats(club: "PitStop Premium", box: profile, history: Array(history.reversed()) + history)
        XCTAssertEqual(stats.podiums, "3")
        XCTAssertEqual(stats.recent.count, 8)
        XCTAssertEqual(stats.recent.first?.label, "06.05  05:30")
        XCTAssertEqual(stats.recent.last?.time, "32.009")
        XCTAssertEqual(stats.average, "32.006")
        let data = try JSONEncoder().encode(stats)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private-"))
        XCTAssertEqual(try JSONDecoder().decode(ClubWidgetStats.self, from: data), stats)
        let legacy = Data(#"{"club":"Drive","best":"33.005","lastSession":false,"linked":true}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(ClubWidgetStats.self, from: legacy).recent.isEmpty)
    }

    @MainActor
    func testPaceAndOverview() throws {
        let samples = [34140, 33562, 33721, 33019, 33177, 32854, 32940, 32605].enumerated().map { index, time in
            ClubWidgetStats.Sample(milliseconds: time, label: "1\(index).05  19:30", position: 8 - index)
        }
        let pit = ClubWidgetStats(club: "PitStop Narvskaya", best: "32.605", races: "46", wins: "8", linked: true,
                                  podiums: "19", samples: samples)
        let primo = ClubWidgetStats(club: "Primo Karting", best: "1:03.125", races: "15", laps: "321",
                                    lastSession: true, linked: true, lastRank: "3",
                                    samples: [.init(milliseconds: 63125, label: "#1"), .init(milliseconds: 63125, label: "#2")])
        XCTAssertEqual(primo.average, "1:03.125")
        XCTAssertEqual(ClubWidgetStats.delta(-335), "−0.335")
        let one = ClubWidgetStats(club: "Drive", best: "32.605", linked: true, samples: Array(samples.suffix(1)))
        XCTAssertNil(one.average)
        XCTAssertNil(one.timeRange)
        XCTAssertEqual(pit.timeRange, 32605 ... 34140)
        XCTAssertEqual(primo.timeRange, 63125 ... 63125)
        XCTAssertEqual(pit.fastestThree.map(\.milliseconds), [32605, 32854, 32940])
        XCTAssertEqual(primo.fastestThree.map(\.label), ["#2", "#1"])
        XCTAssertTrue([ClubWidgetStats.latestKind, ClubWidgetStats.consistencyKind, ClubWidgetStats.topKind]
            .allSatisfy(ClubWidgetStats.kinds.contains))
        for language in ["ru", "en"] {
            let url = try XCTUnwrap(Bundle.main.builtInPlugInsURL).appendingPathComponent("RaceWidget.appex/\(language).lproj")
            let strings = try XCTUnwrap(Bundle(url: url))
            for key in ["My pace", "Latest result", "Consistency", "Personal top 3", "Spread, s", "Driver overview", "Podiums", "Average", "Race bests"] {
                XCTAssertNotEqual(strings.localizedString(forKey: key, value: "missing", table: nil), "missing")
            }
            for (name, stats) in [("pit", pit), ("primo", primo), ("one", one), ("empty", ClubWidgetStats(club: "Drive"))] {
                for style in [ClubWidgetStyle.pace, .overview, .latest, .consistency, .top] {
                    let height: CGFloat = style == .overview ? 345 : 155
                    let width: CGFloat = style == .latest ? 155 : 329
                    let widget = ClubStatsView(family: style == .latest ? .systemSmall : style == .overview ? .systemLarge : .systemMedium,
                                               stats: stats, strings: strings, style: style)
                    try checkAppearance(widget, size: CGSize(width: width, height: height),
                                        language: language, name: "\(name)-\(style)")
                }
            }
        }
    }

    @MainActor
    private func checkAppearance(_ widget: ClubStatsView, size: CGSize, language: String, name: String) throws {
        for scheme in [ColorScheme.light, .dark] {
            let view = widget.padding(16).background(ClubWidgetBackground())
                .environment(\.locale, Locale(identifier: language))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.proposedSize = .init(size)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            let id = "\(language)-\(name)-\(scheme)"
            XCTAssertEqual(image.size, size, id)
            let file = XCTAttachment(image: image)
            file.name = id
            file.lifetime = .keepAlways
            add(file)

            // Check the empty margin and the club title without matching exact glyph pixels.
            let rect = CGRect(x: 0, y: 0, width: size.width * renderer.scale, height: 40 * renderer.scale)
            let header = try XCTUnwrap(image.cgImage?.cropping(to: rect))
            var gray = [UInt8](repeating: 128, count: header.width * header.height)
            try gray.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: header.width, height: header.height,
                                                      bitsPerComponent: 8, bytesPerRow: header.width, space: CGColorSpaceCreateDeviceGray(),
                                                      bitmapInfo: CGImageAlphaInfo.none.rawValue))
                context.draw(header, in: CGRect(x: 0, y: 0, width: header.width, height: header.height))
            }
            if scheme == .light {
                XCTAssertGreaterThan(gray[0], 225, id)
                XCTAssertTrue(gray.contains { $0 < 65 }, id)
            } else {
                XCTAssertLessThan(gray[0], 55, id)
                XCTAssertTrue(gray.contains { $0 > 190 }, id)
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    // ActivityKit can retain ended results while the lock screen displays the finish.
    private var running: [Activity<RaceActivityAttributes>] {
        Activity<RaceActivityAttributes>.activities.filter { $0.activityState != .ended && $0.activityState != .dismissed }
    }

    @MainActor
    func testOpeningPersonalActivityFollowsItsClubWithoutStartingAudio() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["KARTING_ACTIVITY_TEST"] == "1")
        try XCTSkipUnless(running.isEmpty && ActivityAuthorizationInfo().areActivitiesEnabled, "Run on an idle simulator")
        var settings = EngineerSettings()
        settings.enabled = false
        let monitor = PersonalRaceMonitor(engineer: RaceEngineer(settings: settings, audio: .silent))
        let phone = PhoneRaceSession(monitor: monitor)
        phone.selectClub(.drive)
        monitor.startSimulation(on: .premium, arm: false)
        let race = try XCTUnwrap(monitor.current)
        let snapshot = try XCTUnwrap(monitor.liveActivity)
        await monitor.publisher.refresh(snapshot)
        do {
            let first = try XCTUnwrap(running.first)
            XCTAssertEqual(first.attributes.liveURL?.absoluteString, "kartingspb://live/premium")
            XCTAssertGreaterThan(first.content.relevanceScore, 0)
            let status = await phone.respond(to: .init(action: .status, acceptsRaceHaptic: true))
            XCTAssertEqual(status.race?.kart, "17")
            XCTAssertEqual(status.raceDetected, true)
            XCTAssertNil(monitor.engineer.monitoredTrack)
            await monitor.publisher.refresh(snapshot)
            for _ in 0..<100 where first.content.state.detectionAnnounced != true {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(first.content.state.detectionAnnounced, true)
            XCTAssertFalse(RaceActivityPublisher().claimWatchHaptic(race, now: .now))
            XCTAssertEqual(running.map(\.id), [first.id])
        } catch {
            await monitor.publisher.refresh(nil, immediately: true)
            throw error
        }
        await monitor.publisher.refresh(nil, immediately: true)
    }

    @MainActor
    func testActivityKitPauseRecoveryAndOptOut() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["KARTING_ACTIVITY_TEST"] == "1")
        try XCTSkipUnless(running.isEmpty, "Run on an idle simulator")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let publisher = RaceActivityPublisher(defaults: defaults)
        let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: true)
        let driver = LiveDriver(id: "test", position: 2, kart: "17", laps: 6)
        let heat = LiveRace(id: "retry", name: "Test", drivers: [driver], flag: .running)
        let race = PersonalRace(scope: scope, driver: driver, race: heat, origin: .activityBox, received: .now)
        let snapshot = RaceActivitySnapshot(race)
        await publisher.refresh(snapshot)
        do {
            let first = try XCTUnwrap(running.first)
            for signal in [RaceActivityAttributes.ContentState.Status.disconnected, .stale, .live] {
                if signal == .live { await publisher.refresh(snapshot) } else { await publisher.refresh(nil, signal: signal) }
                for _ in 0..<100 where first.content.state.status(stale: false) != signal {
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTAssertEqual(first.content.state.status(stale: false), signal)
                XCTAssertEqual(first.content.state.updatedAt, snapshot.state.updatedAt)
                XCTAssertEqual(running.map(\.id), [first.id])
            }
            defaults.set(false, forKey: PersonalRace.activitySetting)
            XCTAssertFalse(publisher.claimWatchHaptic(race, now: .now))
            await publisher.refresh(snapshot)
            for _ in 0..<100 where !running.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            await publisher.refresh(snapshot)
            XCTAssertTrue(running.isEmpty)
        } catch {
            await publisher.refresh(nil, immediately: true)
            throw error
        }
    }

    // Opt in on a dedicated simulator. Never replace a user's existing Live Activity.
    @MainActor
    func testControlStartsOneWaitAndReusesItsActivity() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["KARTING_ACTIVITY_TEST"] == "1")
        try XCTSkipUnless(running.isEmpty, "Run on an idle simulator")
        let audio = EngineerAudioSession(outputPorts: { [.headphones] }, activate: {}, deactivate: {},
                                         makeUtterance: { _, _ in nil })
        let monitor = PersonalRaceMonitor(engineer: RaceEngineer(settings: .init(), audio: audio))
        let session = PhoneRaceSession(monitor: monitor)
        session.selectClub(.premium)
        monitor.prepareWatchTest(on: .premium)
        let original = StartRaceEngineerIntent.start
        defer { StartRaceEngineerIntent.start = original }
        StartRaceEngineerIntent.start = { try await session.startFromControl() }
        do {
            _ = try await StartRaceEngineerIntent().perform()
            let id = monitor.engineer.sessionID
            let first = try XCTUnwrap(running.first)
            XCTAssertTrue(first.content.state.waiting == true)
            XCTAssertEqual(monitor.engineer.monitoredTrack, .premium)
            _ = try await StartRaceEngineerIntent().perform()
            XCTAssertEqual(monitor.engineer.sessionID, id)
            XCTAssertEqual(running.map(\.id), [first.id])
        } catch {
            await monitor.stop()
            throw error
        }
        await monitor.stop()
        for _ in 0..<100 where !running.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(running.isEmpty)
    }

    private nonisolated static func expireActivity(_ id: String) async {
        guard let activity = Activity<RaceActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.update(ActivityContent(state: activity.content.state, staleDate: Date.now.addingTimeInterval(-1)))
    }

    @MainActor
    func testActivityKitRenewsSelectedDriversDeadlineOnTheSameLap() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["KARTING_ACTIVITY_TEST"] == "1")
        try XCTSkipUnless(running.isEmpty && ActivityAuthorizationInfo().areActivitiesEnabled, "Run on an idle simulator")
        let monitor = PersonalRaceMonitor(engineer: RaceEngineer(settings: .init(), audio: .silent))
        let board = monitor.board(.revo)
        let scope = LiveTimingModel.Scope(track: .revo, api: .activityBox, signedIntoActivityBox: true)
        func sample(_ laps: Int) -> PersonalRace {
            let pilot = LiveDriver(id: "guest", position: 3, name: "Alex", kart: "17", laps: laps, bestLap: 30001)
            let race = LiveRace(id: "heat", name: "Test", drivers: [pilot], flag: .running)
            return PersonalRace(scope: scope, driver: pilot, race: race, origin: .activityBox, received: .now)
        }
        func waitFor(_ condition: () -> Bool) async throws {
            for _ in 0..<100 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        let entry = sample(17)
        board.simulate(entry)
        XCTAssertTrue(monitor.startSelectedEngineer(entry))
        do {
            let first = try XCTUnwrap(monitor.liveActivity)
            XCTAssertEqual(first.state.status(stale: false), .live)
            await monitor.publisher.refresh(first)
            // An obsolete expiry must not stick to the pilot until the next lap.
            let id = try XCTUnwrap(running.first?.id)
            await Self.expireActivity(id)
            let item = try XCTUnwrap(running.first { $0.id == id })
            try await waitFor { item.activityState == .stale }
            XCTAssertEqual(item.activityState, .stale)
            for lap in [17, 18, 19] {
                let next = sample(lap)
                board.simulate(next)
                let snapshot = monitor.activityForDriver(try XCTUnwrap(board.follow(entry)))
                if lap == 17 {
                    var sameLap = first.state
                    sameLap.updatedAt = next.received
                    XCTAssertEqual(snapshot.state, sameLap)
                }
                let updated = await monitor.publisher.updateInBackground(snapshot)
                XCTAssertTrue(updated)
                try await waitFor { item.activityState == .active && item.content.state.laps == lap }
                XCTAssertEqual(item.activityState, .active)
                XCTAssertEqual(item.content.state.driverName, "Alex")
                XCTAssertEqual(item.content.state.laps, lap)
                XCTAssertEqual(item.content.state.status(stale: false), .live)
                XCTAssertEqual(try XCTUnwrap(item.content.staleDate).timeIntervalSince(next.received), 90, accuracy: 1)
            }
        } catch {
            await monitor.stop()
            throw error
        }
        await monitor.stop()
        try await waitFor { running.isEmpty }
        XCTAssertTrue(running.isEmpty)
    }

    @MainActor
    func testActivityKitFollowsSelectedDriver() async throws {
        typealias Live = Activity<RaceActivityAttributes>
        try XCTSkipUnless(ProcessInfo.processInfo.environment["KARTING_ACTIVITY_TEST"] == "1")
        try XCTSkipUnless(running.isEmpty, "Run on an idle simulator")
        XCTAssertTrue(ActivityAuthorizationInfo().areActivitiesEnabled)
        let publisher = RaceActivityPublisher()
        let audio = EngineerAudioSession(outputPorts: { [.headphones] }, activate: {}, deactivate: {},
                                         makeUtterance: { _, _ in nil })
        let monitor = PersonalRaceMonitor(engineer: RaceEngineer(settings: .init(), audio: audio))
        let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: true)
        let board = monitor.board(.premium)
        func sample(_ flag: LiveRace.Phase, id: String = "test-heat") -> PersonalRace {
            let pilot = LiveDriver(id: "test", position: 2, name: "  Alex  ", kart: "17", laps: 6, bestLap: 32005)
            let heat = LiveRace(id: id, name: "Test", drivers: [pilot], flag: flag)
            return PersonalRace(scope: scope, driver: pilot, race: heat, origin: .activityBox, received: .now)
        }
        board.simulate(sample(.finished, id: "previous"))
        monitor.waitForNextHeat(in: scope)
        monitor.waitingActivityChanged()
        do {
            let first = try XCTUnwrap(running.first)
            XCTAssertEqual(first.content.state.waiting, true)
            XCTAssertNil(first.content.state.kart)
            XCTAssertFalse(monitor.startNextHeatIfReady())
            let entry = sample(.running)
            board.simulate(entry)
            XCTAssertTrue(monitor.startNextHeatIfReady())
            monitor.waitingActivityChanged()
            XCTAssertNil(monitor.current)
            let update = try XCTUnwrap(monitor.liveActivity)
            let updated = await publisher.updateInBackground(update)
            XCTAssertTrue(updated)
            // ActivityKit publishes state asynchronously even after update() has returned.
            func delivered(_ expected: RaceActivitySnapshot) async throws -> RaceActivityAttributes.ContentState {
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                repeat {
                    let state = first.content.state
                    if state.driverName == expected.state.driverName, state.finished == expected.state.finished,
                       state.disconnected == expected.state.disconnected, state.outdated == expected.state.outdated,
                       state.heat == expected.state.heat, !state.finished || first.activityState == .ended { return state }
                    try await Task.sleep(for: .milliseconds(50))
                } while ContinuousClock.now < deadline
                enum DeliveryError: Error { case activityUpdateTimedOut }
                throw DeliveryError.activityUpdateTimedOut
            }
            let current = try await delivered(update)
            XCTAssertEqual(current.driverName, "Alex")
            XCTAssertEqual(current.position, 2)
            XCTAssertEqual(current.kart, "17")
            for signal in [RaceActivityAttributes.ContentState.Status.disconnected, .stale, .live] {
                let changed = update.reporting(signal)
                let refreshed = await publisher.updateInBackground(changed)
                XCTAssertTrue(refreshed)
                let state = try await delivered(changed)
                XCTAssertEqual(state.status(stale: false), signal)
                XCTAssertEqual(state.updatedAt, current.updatedAt)
            }
            board.simulate(sample(.finished))
            let finish = try XCTUnwrap(monitor.updateForegroundEngineer())
            await publisher.refresh(finish)
            let result = try await delivered(finish)
            XCTAssertTrue(result.finished)
            XCTAssertEqual(result.driverName, "Alex")
            XCTAssertEqual(first.activityState, .ended)
            await publisher.refresh(finish)
            XCTAssertFalse(Live.activities.contains { $0.activityState == .active })
        } catch {
            await publisher.refresh(nil, immediately: true)
            throw error
        }
        await publisher.refresh(nil, immediately: true)
        XCTAssertFalse(Live.activities.contains { $0.activityState == .active })
    }
    #endif
}
