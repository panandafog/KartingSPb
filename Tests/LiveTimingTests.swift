import AVFoundation
import KartingCore
import Foundation
import Testing
@testable import Karting

struct LiveTimingTests {
    private let arrival = Date(timeIntervalSince1970: 1_796_325_239)

    @MainActor @Test func lapBarUsesFrameTimeAndResetsAtTheActualCrossing() {
        let lap = arrival...arrival.addingTimeInterval(30)
        func fraction(_ seconds: TimeInterval) -> Double {
            LiveLapProgressBar.fraction(in: lap, at: arrival.addingTimeInterval(seconds))
        }
        #expect(fraction(-1) == 0 && fraction(15) == 0.5 && fraction(31) == 1)
        let frames = (0...60).map { fraction(10.5 + Double($0) / 60) }
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0 < $1 && $1 - $0 < 0.0006 })
        let crossing = arrival.addingTimeInterval(29)
        #expect(LiveLapProgressBar.fraction(in: crossing...crossing.addingTimeInterval(31), at: crossing) == 0)
        #expect(LiveLapProgressBar.fraction(in: crossing...crossing, at: crossing) == 0)
    }

    @Test
    func sourceLabelsUseTheConnectedProviderAndDistinguishTheArchive() {
        #expect(DataSource.live(on: .drive, origin: .standard) == .kartChronoLive)
        #expect(DataSource.live(on: .narvskaya, origin: .standard) == .publicLive)
        #expect(DataSource.live(on: .premium, origin: .activityBox) == .activityBoxLive)
        #expect(RaceTrack.drive.archiveDataSource == .kartChronoArchive)
        #expect(RaceTrack.premium.archiveDataSource == .publicArchive)
        #expect(DataSource.activityBoxSaved != .activityBoxLive)
    }

    @Test
    func liveDriverUsesTheExactTrackAndDriverIDForProfiles() throws {
        let driver = LiveDriver(id: "158", name: "Андрей")
        let narvskaya = try #require(driver.profile(on: .narvskaya))
        let premium = try #require(driver.profile(on: .premium))
        #expect(narvskaya.url.path == "/tracks/narvskaya/drivers/158")
        #expect(premium.url.path == "/tracks/premium/drivers/158")
        #expect(driver.profile(on: .drive) == nil)
        #expect(LiveDriver(id: "-1005").profile(on: .narvskaya) == nil)
        #expect(driver.pilotDestination(on: .narvskaya, origin: .standard) == .timingProfile(reference: narvskaya, name: "Андрей"))
    }

    @Test
    func activityBoxPilotNavigationKeepsTheSelectedDriversResult() {
        let driver = LiveDriver(id: "158", position: 2, name: "  Андрей\n", kart: "5", laps: 6, bestLap: 32000)
        let destination = driver.pilotDestination(on: .premium, origin: .activityBox, raceName: "Финал", observedAt: arrival)
        let expected = ActivityBoxLivePilot(track: .premium, name: "Андрей", raceName: "Финал", observedAt: arrival, driver: driver)
        #expect(destination == .activityBoxPilot(expected))
        let namesake = LiveDriver(id: "159", position: 1, name: "Андрей", kart: "9", laps: 6, bestLap: 31000)
        let otherDestination = namesake.pilotDestination(on: .premium, origin: .activityBox, raceName: "Финал", observedAt: arrival)
        #expect(destination != otherDestination)
        #expect(destination != driver.pilotDestination(on: .drive, origin: .activityBox, raceName: "Финал", observedAt: arrival))
        #expect(LiveDriver(id: "158", name: " — ").pilotDestination(on: .premium, origin: .activityBox) == nil)
        #expect(LiveDriver(id: "158").pilotDestination(on: .premium, origin: .activityBox) == nil)
        #expect(driver.pilotDestination(on: .premium, origin: nil) == nil)
    }

    @Test
    func apexUpdatesPositionsAndLapProgressFromTimingDeltas() throws {
        var feed = ApexLiveState()
        let keepalive = feed.apply("keepalive", receivedAt: arrival)
        #expect(keepalive == nil)
        let frame = """
        init|r
        title2||Final
        grid||<table><tr><td data-type="dr">Driver</td><td data-type="lap">Laps</td><td data-type="llp">Last lap</td></tr><tr data-id="a" data-pos="1"><td>One</td><td data-id="a-laps">4</td><td data-id="a-time">28.104</td></tr><tr data-id="b" data-pos="2"><td>Two</td><td>4</td><td>28.310</td></tr></table>
        """
        let snapshot = feed.apply(frame, receivedAt: arrival)
        let initial = try #require(snapshot)
        #expect(initial.name == "Final")
        #expect(initial.drivers.map(\.id) == ["a", "b"])
        #expect(initial.drivers.first?.laps == 4)
        #expect(initial.phase(at: arrival) == .snapshot)
        #expect(initial.latestTiming == nil)

        let passing = arrival.addingTimeInterval(30)
        let delta = "a-laps||5\na-time||27.950\na|#|2\nb|#|1"
        let update = feed.apply(delta, receivedAt: passing)
        let updated = try #require(update)
        let driver = try #require(updated.drivers.first(where: { $0.id == "a" }))
        #expect(updated.drivers.map(\.id) == ["b", "a"])
        #expect(driver.laps == 5)
        #expect(driver.lastLap == 27_950)
        #expect(driver.lapStartedAt == passing)
        #expect(updated.lastNewLap == passing)
        #expect(updated.phase(at: passing) == .running)

        let next = passing.addingTimeInterval(1)
        let repeatUpdate = feed.apply(delta, receivedAt: next)
        let repeated = try #require(repeatUpdate)
        #expect(repeated.lastNewLap == passing)
        let reset = feed.apply("init|n", receivedAt: next)
        let finished = try #require(reset)
        #expect(finished.phase(at: next) == .waiting)
        #expect(finished.drivers.isEmpty)
        #expect(finished.lastNewLap == nil)
    }

    @Test
    func apexPollingKeepsItsCursorAcrossAnEmptyResponse() throws {
        var polling = ApexLivePolling()
        let snapshot = try polling.payload(from: "12@34@init|r")
        #expect(snapshot == "init|r")
        let empty = try polling.payload(from: "")
        #expect(empty == nil)
        let query = URLComponents(url: polling.nextURL(at: arrival), resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.first { $0.name == "init" }?.value == "12")
        #expect(query?.first { $0.name == "index" }?.value == "34")
    }

    @Test
    func primoDriverDetailsKeepLapsSectorsAndPitsScopedToTheSelectedDriver() throws {
        let reference = try #require(PrimoLiveDriverReference(raceID: "race", driverID: "r12"))
        #expect(reference.driverID == "12")
        #expect(PrimoLiveDriverReference(raceID: "race", driverID: "r12#") == nil)
        #expect(PrimoLiveDriverReference(raceID: nil, driverID: "r12") == nil)
        let laps = """
        D121.L9#1|2|3|4
        D12.L3#9072G|0|9581|28066P
        D12.L2#0|0|0|30000
        D12.L1#0|0|0|0
        """
        let info = """
        D12.P1#1|2|0|0|9530|0|0|0|0
        D12.INF#<info id="12" center="51" member="9801"><driver member="700"></driver></info>
        """
        let details = PrimoLiveDriverDetails.parse(laps: laps, info: info, reference: reference)
        #expect(details.laps.map(\.id) == [2, 3])
        #expect(details.laps.last?.time == 28_066)
        #expect(details.laps.last?.sectors == [9_072, nil, 9_581])
        #expect(details.pits.first?.lap == 2)
        #expect(details.pits.first?.duration == 9_530)
        #expect(details.memberID == "9801")
        let differentCenter = info.replacingOccurrences(of: #"center="51""#, with: #"center="52""#)
        #expect(PrimoLiveDriverDetails.parse(laps: laps, info: differentCenter, reference: reference).memberID == nil)
        let missingInfo = PrimoLiveDriverDetails.parse(laps: laps, info: nil, reference: reference)
        #expect(missingInfo.laps.count == 2)
        #expect(!missingInfo.infoAvailable)
    }

    @Test
    func primoDriverDetailsRequestAnExpandedLapWindowForOneDriver() async throws {
        let transport = PrimoDetailTransport()
        let reference = try #require(PrimoLiveDriverReference(raceID: "race", driverID: "r12"))
        let details = try await PrimoLiveDetailsClient(http: transport).details(for: reference, lapLimit: 60)
        let commands = await transport.commands
        #expect(commands == ["D#-60#D12.L", "D#-999#D12.P#1#D12.INF"])
        #expect(details.laps.first?.time == 28_066)
    }

    private actor PrimoDetailTransport: HTTPTransport {
        var commands: Set<String> = []

        func data(for request: URLRequest, retry: Bool) async throws -> Data {
            #expect(request.url?.path == "/live-timing/commonv2/functions/request.php")
            #expect(request.httpMethod == "POST")
            let body = try #require(request.httpBody)
            let form = String(decoding: body, as: UTF8.self)
            let fields = URLComponents(string: "https://example.invalid/?\(form)")?.queryItems
            #expect(fields?.first { $0.name == "port" }?.value == "8300")
            let command = try #require(fields?.first { $0.name == "request" }?.value)
            commands.insert(command)
            return Data(command.hasSuffix(".L") ? "D12.L1#0|0|0|28066".utf8 : "".utf8)
        }
    }

    @Test
    func primoLiveClockUsesPacketTimeAndResetsBetweenSessions() throws {
        var feed = ApexLiveState()
        let snapshot = feed.apply("init|r\ndyn2|countdown_text|17000_left", receivedAt: arrival)
        let initial = try #require(snapshot)
        #expect(initial.progress(at: arrival.addingTimeInterval(4)) == .remainingTime(seconds: 13))
        #expect(initial.progress(at: arrival.addingTimeInterval(20)) == .remainingTime(seconds: 0))
        let quiet = feed.apply("dyn2|text|Done", receivedAt: arrival.addingTimeInterval(21))
        #expect(quiet?.progress == nil)
        let restarted = feed.apply("init|r\ndyn1|count|8000", receivedAt: arrival)
        #expect(restarted?.id != initial.id)
        #expect(restarted?.progress(at: arrival.addingTimeInterval(4)) == .elapsed(seconds: 12))
    }

    @Test
    func primoDebugShapeContainsSchemaAndNoMessageValues() {
        let shape = ApexLiveState.diagnosticShape("""
        init|r
        title2||Private race title
        grid||<tr><td data-type="dr">Name</td><td data-type="lap">Laps</td></tr><tr data-id="r123"><td>Private driver name</td></tr>
        r123|*|28066
        """)
        #expect(shape.contains("columns=[dr,lap]"))
        #expect(shape.contains("passing=1"))
        #expect(!shape.contains("Private"))
        #expect(!shape.contains("r123"))
        #expect(!shape.contains("<tr"))
    }

    @Test
    func timingSnapshotKeepsTheOriginalPassingTimeInsteadOfPacketTime() throws {
        let earlier = arrival.addingTimeInterval(-3600)
        let oldTime = Int(earlier.timeIntervalSince1970 * 1000)
        var feed = TimingLiveState(track: .narvskaya)
        let frame = """
        {"id":41,"mode":0,"serverTime":1796325239000,"pitlaneKarts":[101,102],
         "drivers":[{"driver":{"id":12},"laps":[{"number":3,"time":35000,"receivedAt":\(oldTime)}]}]}
        """
        let snapshot = feed.apply(frame, now: arrival)
        let race = try #require(snapshot)
        #expect(race.lastPassingAt == earlier)
        #expect(race.latestTiming?.date == earlier)
        #expect(race.phase(at: arrival) == .snapshot)
        #expect(race.pitlaneKarts == [101, 102])

        let freshTime = Int(arrival.timeIntervalSince1970 * 1000)
        let update = feed.apply(
            """
            {"id":41,"drivers":[{"driver":{"id":12},"laps":[{"number":4,"time":36000,"receivedAt":\(freshTime)}]}]}
            """, now: arrival
        )
        let running = try #require(update)
        #expect(running.lastPassingAt == arrival)
        #expect(running.phase(at: arrival) == .running)
        let late = feed.apply(frame, now: arrival.addingTimeInterval(30))
        #expect(late?.lastPassingAt == arrival)
    }

    @Test
    func kartChronoReadsCommonStartAndUsesSourceTimestamps() throws {
        let start = arrival.addingTimeInterval(-600)
        let last = arrival.addingTimeInterval(-10)
        let startTime = Int(start.timeIntervalSince1970 * 1000)
        let endTime = Int(last.timeIntervalSince1970 * 1000)
        var feed = KartChronoLiveState()
        let snapshot = feed.apply(
            """
            {"111":"heat","107":1,"501":"Base Config","changes":{
              "-1":{"0":{"403":-1,"405":\(startTime),"411":0,"412":3,"413":\(endTime)}},
              "-2":{"0":{"403":-1,"405":\(startTime),"411":0}}
             },"results":{"-1":{"1":1,"21":"Rimo Evo6","11":27901,"12":28000,"32":29000}}}
            """, now: arrival
        )
        let race = try #require(snapshot)
        #expect(race.startedAt == start)
        #expect(race.lastSessionAt == last)
        #expect(race.latestTiming?.label == "Последняя запись сессии")
        #expect(race.configuration == "Base Config")
        #expect(race.drivers.first?.kartModel == "Rimo Evo6")
        #expect(race.drivers.first?.previousLap == 27901)
        #expect(race.drivers.first?.averageLap == 29000)

        let timestamp = Int64(arrival.timeIntervalSince1970 * 1000)
        let record: [Int32] = [-1, 7, 4, 4, 1, 0, 0, 0, 28000,
                               Int32(truncatingIfNeeded: timestamp), Int32(timestamp >> 32), 2, 0]
        var packet = Data("BINLAPS:".utf8)
        for value in record {
            var word = value.littleEndian
            withUnsafeBytes(of: &word) { packet.append(contentsOf: $0) }
        }
        let update = feed.applyLaps(packet)
        #expect(update?.lastPassingAt == arrival)
        #expect(update?.latestTiming?.label == "Последняя отсечка")
        let next = feed.apply(#"{"111":"another"}"#, now: arrival)
        #expect(next?.startedAt == nil)
        #expect(next?.latestTiming == nil)
    }

    @Test
    func timingMergesDeltasAndKeepsTheLastValidLap() throws {
        var feed = TimingLiveState(track: .premium)
        let initialFrame = feed.apply(
            """
            {"id":41,"track":"premium","name":"Заезд 41","mode":1,"drivers":[
                {"driver":{"id":12,"name":"Первый"},"position":1,"number":6,"stint":{"kart":8},
                 "laps":[{"number":1,"time":37103},{"number":2,"time":36290}]},
                {"driver":{"id":14,"name":"Второй"},"position":2,"number":9,
                 "laps":[{"number":1,"time":39880}]}
            ]}
            """, now: arrival
        )
        let initial = try #require(initialFrame)
        #expect(initial.phase(at: arrival) == .snapshot)
        #expect(initial.drivers.first?.kart == "8")
        #expect(initial.drivers.first?.bestLap == 36290)
        #expect(initial.drivers.first?.previousLap == 37103)
        #expect(initial.drivers.first?.lapBeforePrevious == nil)

        let updateFrame = feed.apply(
            """
            {"id":41,"track":"premium","drivers":[
                {"driver":{"id":12},"laps":[null,{"number":3,"time":36008}]}
            ]}
            """, now: arrival
        )
        let update = try #require(updateFrame)
        #expect(update.phase(at: arrival) == .running)
        #expect(update.drivers.map(\.id) == ["12", "14"])
        #expect(update.drivers.first?.laps == 3)
        #expect(update.drivers.first?.lastLap == 36008)
        #expect(update.drivers.first?.previousLap == 36290)
        #expect(update.drivers.first?.lapBeforePrevious == 37103)
        #expect(update.drivers.first?.bestLap == 36008)
        #expect(update.phase(at: arrival.addingTimeInterval(181)) == .snapshot)

        let lateFrame = feed.apply(
            #"{"id":41,"track":"premium","drivers":[{"driver":{"id":12},"laps":[{"number":2,"time":36290}]}]}"#,
            now: arrival.addingTimeInterval(30)
        )
        let late = try #require(lateFrame)
        #expect(late.drivers.first?.lastLap == 36008)
        #expect(late.drivers.first?.lapBeforePrevious == 37103)
        #expect(late.lastNewLap == arrival)
        let unrelated = feed.apply(#"{"id":70,"track":"narvskaya","drivers":[]}"#, now: arrival)
        #expect(unrelated == nil)

        let nextFrame = feed.apply(#"{"id":42,"track":"premium","name":"Заезд 42 Pit\u0053top","drivers":[]}"#, now: arrival)
        let next = try #require(nextFrame)
        #expect(next.name == "Заезд 42")
        #expect(next.phase(at: arrival) == .waiting)
        #expect(next.drivers.isEmpty)
    }

    @Test
    func kartChronoPreservesPartialUpdatesAndHonorsFinishFlag() throws {
        var feed = KartChronoLiveState()
        let initialFrame = feed.apply(
            """
            {"command":"clear","111":"heat-a","104":"Заезд 7","106":0,"results":{
                "-8":{"1":1,"3":"39","4":"Пилот &amp; Ко","6":26977,"10":27553,"13":55},
                "-9":{"1":2,"3":42,"4":"Второй","6":27012,"13":54}
            }}
            """, now: arrival
        )
        let initial = try #require(initialFrame)
        #expect(initial.phase(at: arrival) == .snapshot)
        #expect(initial.drivers.first?.name == "Пилот & Ко")
        #expect(initial.drivers.last?.kart == "42")

        let clockFrame = feed.apply(#"{"100":120,"results":{"-8":{"5":2}}}"#, now: arrival)
        let clock = try #require(clockFrame)
        #expect(clock.drivers == initial.drivers)
        #expect(clock.progress == .elapsed(seconds: 120))
        let updateFrame = feed.apply(#"{"results":{"-8":{"10":26901,"6":26901,"13":56}}}"#, now: arrival)
        let update = try #require(updateFrame)
        #expect(update.phase(at: arrival) == .running)
        #expect(update.drivers.count == 2)
        #expect(update.drivers.first?.position == 1)
        #expect(update.drivers.first?.lastLap == 26901)
        #expect(update.drivers.first?.bestLap == 26901)

        let finishFrame = feed.apply(#"{"106":3}"#, now: arrival)
        let finish = try #require(finishFrame)
        #expect(finish.phase(at: arrival) == .finished)
        let nextFrame = feed.apply(#"{"command":"clear","111":"heat-b","104":"Pit&#45;Stop — Заезд 8","106":4}"#, now: arrival)
        let next = try #require(nextFrame)
        #expect(next.name == "Заезд 8")
        #expect(next.drivers.isEmpty)
        #expect(next.phase(at: arrival) == .warmup)
        #expect(next.progress == nil)
    }

    @Test
    func kartChronoDecodesBothGapsAndMergesRaceProgress() throws {
        var feed = KartChronoLiveState()
        let snapshot = feed.apply(
            #"{"111":"a","108":"finishByLaps","102":62,"103":6,"results":{"-1":{"1":2,"14":1653,"15":-1}}}"#,
            now: arrival
        )
        let first = try #require(snapshot)
        #expect(first.progress == .remainingLaps(6, total: 62))
        #expect(first.drivers.first?.leaderGap == .milliseconds(1653))
        #expect(first.drivers.first?.interval == .laps(1))

        let updateFrame = feed.apply(#"{"103":0,"results":{"-1":{"14":-200000,"15":0}}}"#, now: arrival)
        let update = try #require(updateFrame)
        #expect(update.progress == .remainingLaps(0, total: 62))
        #expect(update.drivers.first?.leaderGap == .sectors(2))
        #expect(update.drivers.first?.interval == nil)

        let timedFrame = feed.apply(#"{"111":"b","108":"finishByTime","101":45,"100":300}"#, now: arrival)
        let timed = try #require(timedFrame)
        #expect(timed.progress == .remainingTime(seconds: 45))
        #expect(timed.drivers.isEmpty)
    }

    @Test
    func timingShowsRaceGapAndStintWithoutRewindingOnLateLaps() throws {
        var feed = TimingLiveState(track: .narvskaya)
        let snapshot = feed.apply(
            """
            {"id":42,"mode":0,"elapsed":822988,"drivers":[{"driver":{"id":12},"position":2,
             "laps":[{"number":11,"time":74917,"gapTime":1043}],
             "stint":{"number":1,"length":11,"avgTime":74841,"bestTime":72705,"kart":42}}]}
            """, now: arrival
        )
        let first = try #require(snapshot)
        #expect(first.progress == .elapsed(seconds: 822))
        #expect(first.drivers.first?.leaderGap == .milliseconds(1043))
        #expect(first.drivers.first?.stint?.averageLap == 74841)

        let lateFrame = feed.apply(
            #"{"id":42,"elapsed":1000,"drivers":[{"driver":{"id":12},"laps":[{"number":10,"time":74001,"gapTime":999}]}]}"#,
            now: arrival
        )
        let late = try #require(lateFrame)
        #expect(late.progress == first.progress)
        #expect(late.drivers.first?.leaderGap == first.drivers.first?.leaderGap)
        let changeFrame = feed.apply(
            #"{"id":42,"drivers":[{"driver":{"id":12},"position":1,"stint":{"number":2,"length":1,"kart":43}}]}"#,
            now: arrival
        )
        let change = try #require(changeFrame)
        #expect(change.drivers.first?.leaderGap == nil)
        #expect(change.drivers.first?.stint == LiveStint(number: 2, laps: 1))

        let timeAttackFrame = feed.apply(
            #"{"id":43,"mode":1,"elapsed":0,"drivers":[{"driver":{"id":12},"position":2,"laps":[{"number":4,"time":74560,"gapTime":100}]}]}"#,
            now: arrival
        )
        let timeAttack = try #require(timeAttackFrame)
        #expect(timeAttack.progress == nil)
        #expect(timeAttack.drivers.first?.leaderGap == nil)
        #expect(timeAttack.drivers.first?.previousLap == nil)
    }

    @Test
    func kartChronoMergesTimersAndPitStopsWithoutAddingUnknownDrivers() throws {
        var feed = KartChronoLiveState()
        let snapshot = feed.apply(
            """
            {"111":"heat-a","results":{"-1":{"1":1,"27":2,"28":31625}},
             "sessions":{"-1":{"29":814000,"44":3150},"-2":{"44":1234}}}
            """, now: arrival
        )
        let race = try #require(snapshot)
        #expect(race.drivers.map(\.id) == ["-1"])
        #expect(race.drivers.first?.sessionTime == 814000)
        #expect(race.drivers.first?.currentLapTime == 3150)
        #expect(race.drivers.first?.pitCount == 2)
        #expect(race.drivers.first?.pitTime == 31625)

        let timer = feed.apply(#"{"sessions":{"-1":{"44":0}}}"#, now: arrival)
        #expect(timer?.drivers.first?.currentLapTime == 0)
        #expect(timer?.drivers.first?.sessionTime == 814000)
        #expect(timer?.drivers.first?.pitCount == 2)

        let reset = feed.apply(#"{"111":"heat-b","results":{"-1":{"1":1,"27":0,"28":0}}}"#, now: arrival)
        #expect(reset?.drivers.first?.currentLapTime == nil)
        #expect(reset?.drivers.first?.sessionTime == nil)
        #expect(reset?.drivers.first?.pitCount == nil)
        #expect(reset?.drivers.first?.pitTime == nil)
    }

    @Test
    func freshlyConnectedReaderStartsFromItsOwnSnapshot() throws {
        let frame = """
        {"command":"clear","111":"heat-b","104":"Заезд 8","106":0,
         "results":{"-12":{"1":1,"3":21,"10":26901,"13":5}}}
        """
        var freshFeed = KartChronoLiveState()
        let reconnectedFrame = freshFeed.apply(frame, now: arrival)
        let reconnected = try #require(reconnectedFrame)
        #expect(reconnected.drivers.map(\.id) == ["-12"])
        #expect(reconnected.phase(at: arrival) == .snapshot)
    }

    @Test
    func kartChronoReadsItsPublicTrackIdentifier() throws {
        let endpoint = try LiveTimingEndpoint.kartChrono(page: #"<script>var trackId = "drive-test_1";</script>"#)
        #expect(endpoint.request.url?.absoluteString == "wss://kartchrono.com:9180")
        #expect(endpoint.request.value(forHTTPHeaderField: "Origin") == "https://rodeodrive.kartchrono.com")
        #expect(endpoint.subscription == #"{"trackId":"drive-test_1"}"#)
        #expect(throws: ArchiveError.self) {
            try LiveTimingEndpoint.kartChrono(page: "<html></html>")
        }
    }
}

struct ActivityBoxLiveTimingTests {
    @Test
    func computesIntervalsOnlyForAdjacentDriversOnTheLeadersLap() throws {
        let frame = """
        {"S":1,"N":"[HEAT] 42","D":[
          {"D":11,"P":1,"L":10,"G":""},
          {"D":12,"P":2,"L":10,"G":"+11.911"},
          {"D":13,"P":3,"L":10,"G":"+12.416"},
          {"D":15,"P":5,"L":10,"G":"+13.699"},
          {"D":16,"P":6,"L":9,"G":"+1 круг"},
          {"D":17,"P":7,"L":9,"G":"+18.338"}]}
        """
        let snapshot = try #require(ActivityBoxLiveSnapshot.decode(Data(frame.utf8)))
        let race = snapshot.race(at: .now)
        #expect(race.drivers.map(\.interval) == [nil, .milliseconds(11_911), .milliseconds(505), nil, nil, nil])
    }

    @Test
    func memberComparisonUsesIndependentRecordsAndRedactsIDs() throws {
        let start = try #require(ActivityBoxDate.parse("2026-12-02T18:17:00+03:00"))
        let frame = """
        {"S":4,"T":\(Int(start.timeIntervalSince1970) + 10800),"D":[
          {"D":1,"P":1,"N":"Alex","K":"17","B":32100,"M":"112233"},
          {"D":2,"P":2,"N":"Ben","K":"18","B":32200,"M":445566},
          {"D":3,"P":3,"N":"Cal","K":"19","B":32300,"M":778899},
          {"D":4,"P":4,"N":"Dan","K":"20","B":32400,"M":778899}]}
        """
        let race = try #require(ActivityBoxLiveSnapshot.decode(Data(frame.utf8))).race(at: start.addingTimeInterval(600))
        let rows = try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: Data("""
        [
          {"position":1,"participant":"Alex","personId":"112233","kart":"17","date":"2026-12-02T18:17:00+03:00","score":"32.100"},
          {"position":2,"participant":"Ben","personId":"999999","kart":"18","date":"2026-12-02T18:17:00+03:00","score":"32.200"},
          {"position":3,"participant":"Cal","personId":"778899","kart":"19","date":"2026-12-02T18:17:00+03:00","score":"32.300"}
        ]
        """.utf8))
        let window = ActivityBoxRacePortraits.window(around: start)
        #expect(race.startedAt == nil)
        let slot = try #require(race.rankingSlot)
        let report = race.memberComparison(track: .revo, startedAt: slot, records: rows, windows: [window])
        #expect(report == "M values=4 duplicate groups=1 ranking rows=3 comparable=2 equal=1 different=1")
        #expect(race.drivers.allSatisfy { $0.activityBoxPersonID == nil })
        #expect(race.memberComparison(track: .revo, startedAt: start, records: [], windows: [window]).contains("comparable=0"))
    }

    @Test
    func memberDiagnosticSeparatesZerosFromMissingAndInvalidValues() throws {
        let data = Data("""
        {"S":1,"D":[{"D":1,"M":0},{"D":2,"M":"0"},{"D":3},{"D":4,"M":null},{"D":5,"M":""}]}
        """.utf8)
        let snapshot = try #require(ActivityBoxLiveSnapshot.decode(data))
        let report = try #require(snapshot.identityDiagnostic(owner: nil))
        #expect(report.contains("M=0 distinct=0 zero=2 missingOrNull=2 invalid=1"))
        #expect(snapshot.race(at: .now).drivers.allSatisfy { $0.diagnosticWebMemberID == nil })
    }

    @Test
    func webMemberIDsAreDiagnosticOnly() throws {
        let frame = """
        {"S":1,"D":[{"D":1,"P":1,"M":12345678901234567},{"D":2,"P":2,"M":"112233","personId":112233},{"D":3,"P":3,"M":0}]}
        """
        let snapshot = try #require(ActivityBoxLiveSnapshot.decode(Data(frame.utf8)))
        let report = try #require(snapshot.identityDiagnostic(owner: "12345678901234567"))
        #expect(report.contains("M=2 distinct=2"))
        #expect(report.contains("matches=1 ownerMatches=1"))
        #expect(!report.contains("112233") && !report.contains("12345678901234567"))
        #expect(snapshot.race(at: .now).drivers.compactMap(\.activityBoxPersonID) == ["112233"])
    }

    @Test
    func directSnapshotDecodesRaceAndTimingAndWaitsForANewLap() throws {
        let first = Data("""
        {"S":1,"N":"[HEAT] 42","T":1796400000,"CS":1,"C":336754,"L":50,"E":2,
         "D":[{"D":27,"N":"Саша","P":2,"K":"9","L":9,"T":31234,"B":30992,"A":31200,"G":"+1 круг","personId":"pilot-27"},
              {"D":42,"N":"Ира","P":1,"K":"5","L":10,"T":31335,"B":30994,"A":31216,"G":""}]}
        """.utf8)
        let now = Date(timeIntervalSince1970: 1_796_400_400)
        let snapshot = try JSONDecoder().decode(ActivityBoxLiveSnapshot.self, from: first)
        let race = snapshot.race(at: now)
        #expect(race.name == "Заезд 42")
        #expect(race.flag == .running)
        #expect(race.startedAt == Date(timeIntervalSince1970: 1_796_400_000))
        #expect(race.progress == .remainingLaps(50, total: nil))
        #expect(race.drivers.map(\.id) == ["42", "27"])
        #expect(race.drivers.map(\.activityBoxPersonID) == [nil, "pilot-27"])
        #expect(race.drivers.first?.averageLap == 31216)
        #expect(race.drivers.last?.leaderGap == .laps(1))
        #expect(race.latestTiming == nil)

        let changed = String(decoding: first, as: UTF8.self).replacingOccurrences(of: #""L":9"#, with: #""L":10"#)
        let second = try JSONDecoder().decode(ActivityBoxLiveSnapshot.self, from: Data(changed.utf8))
        let received = now.addingTimeInterval(31)
        #expect(second.race(at: received, previous: race).lastNewLap == received)
    }

    @Test
    func idleFrameClearsOldDriversAndFutureTimestampIsHidden() throws {
        let idle = Data(#"{"S":0,"N":"[HEAT] 42","T":1796400000,"D":[{"D":42,"L":5}]}"#.utf8)
        let running = Data(#"{"S":2,"N":"[HEAT] 43","T":1796400000,"E":1,"CS":1,"C":3200,"D":[{"D":42,"L":5}]}"#.utf8)
        let now = Date(timeIntervalSince1970: 1_796_399_000)
        let decoder = JSONDecoder()
        let paused = try decoder.decode(ActivityBoxLiveSnapshot.self, from: running).race(at: now)
        #expect(paused.flag == .paused)
        #expect(paused.startedAt == nil)
        #expect(paused.progress == .remainingTime(seconds: 3))
        let waiting = try decoder.decode(ActivityBoxLiveSnapshot.self, from: idle).race(at: now, previous: paused)
        #expect(waiting.flag == .waiting)
        #expect(waiting.drivers.isEmpty)
    }

    @Test
    func subscriptionUsesAnnouncedSecureServerWithoutForwardingCredentials() throws {
        let config = Data(#"{"settings":{"host":"webserver8.sms-timing.com","wssPort":10015},"resources":[{"resourceId":"RACE 1"}]}"#.utf8)
        let endpoint = try ActivityBoxLiveEndpoint(settings: config, venue: "premium")
        #expect(endpoint.request.url?.absoluteString == "wss://webserver8.sms-timing.com:10015/")
        #expect(endpoint.request.allHTTPHeaderFields?.isEmpty ?? true)
        #expect(endpoint.subscription == "START RACE 1@premium")
    }
}

struct ActivityBoxLiveKartObservationTests {
    @Test
    func onlyConsecutiveLapsOnTheSameKartEnterTheSample() throws {
        let before = try snapshot("""
        {"S":1,"N":"Повторяющийся заезд","T":1796400000,"D":[
          {"D":11,"K":"8","L":3,"T":31200},{"D":22,"K":"9","L":2,"T":32300},
          {"D":33,"K":"10","L":2,"T":30200},{"D":44,"K":"11","L":3,"T":31000}]}
        """)
        let after = try snapshot("""
        {"S":4,"N":"Повторяющийся заезд","T":1796400000,"D":[
          {"D":11,"K":"8","L":4,"T":31500},{"D":22,"K":"12","L":3,"T":32600},
          {"D":33,"K":"10","L":4,"T":30300},{"D":44,"K":"11","L":3,"T":31000},
          {"D":55,"K":"13","L":4,"T":31100}]}
        """)
        let sample = try #require(after.kartSamples(after: before))
        #expect(sample.lapsByKart == ["8": 31500])
        #expect(sample.participantIDs == [11, 22, 33, 44, 55])
        #expect(before.kartSamples(after: before) == nil)
        #expect(after.kartSamples(after: after) == nil)
        let differentHeat = try snapshot("""
        {"S":1,"N":"Новый заезд","T":1796400000,"D":[{"D":11,"K":"8","L":4,"T":31500}]}
        """)
        #expect(differentHeat.kartSamples(after: before) == nil)
    }

    @Test
    func savedStatisticsUseOneBestPerHeatAndTrackTheObservationWindow() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "observations.json")
        let store = ActivityBoxKartLapStore(archiveURL: url)
        let end = Date(timeIntervalSince1970: 1_796_500_000)
        let heat = ActivityBoxLiveKartSamples.HeatKey(name: "Финал", timestamp: 1796400000)
        let first = end.addingTimeInterval(-240)
        let legacy = Data("""
        [{"key":{"name":"Финал","timestamp":1796400000},"firstObservedAt":\(first.timeIntervalSinceReferenceDate),
          "participantIDs":[11,12],"bestByKart":{"8":32100,"9":34000}}]
        """.utf8)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try legacy.write(to: url)
        let second = ActivityBoxLiveKartSamples(heat: heat, participantIDs: [12, 13], lapsByKart: ["8": 31500, "9": 35000])
        await store.record(second, on: .premium, at: first.addingTimeInterval(31))
        await store.record(.init(heat: heat, participantIDs: [12, 13], lapsByKart: ["8": 28000]), on: .narvskaya, at: first)
        // Same broadcast title and timestamp can be reused. A distinct roster keeps this heat separate.
        await store.record(.init(heat: heat, participantIDs: [21, 22], lapsByKart: ["8": 35500]), on: .premium, at: end)
        let older = ActivityBoxLiveKartSamples.HeatKey(name: "Тренировка", timestamp: 1796000000)
        await store.record(.init(heat: older, participantIDs: [31], lapsByKart: ["8": 33100]), on: .premium, at: end.addingTimeInterval(-2 * 86_400))

        let reopened = ActivityBoxKartLapStore(archiveURL: url)
        let today = await reopened.kartStatistics(for: .day, on: .premium, now: end)
        let kart = try #require(today.first { $0.id == "8" })
        #expect(kart.bestLap == 31500)
        #expect(kart.heatCount == 2)
        #expect(kart.averageLap == 33500)
        #expect(today.first { $0.id == "9" }?.bestLap == 34000)
        #expect(today.first { $0.id == "9" }?.averageLap == nil)
        let narvskaya = await reopened.kartStatistics(for: .day, on: .narvskaya, now: end)
        #expect(narvskaya.first?.bestLap == 28000)
        #expect(narvskaya.first?.heatCount == 1)
        #expect(await reopened.kartStatistics(for: .day, on: .drive, now: end).isEmpty)
        let week = await reopened.kartStatistics(for: .week, on: .premium, now: end)
        #expect(week.first { $0.id == "8" }?.averageLap == 33367)
        let expired = await reopened.kartStatistics(for: .fortnight, on: .premium, now: end.addingTimeInterval(15 * 86_400))
        #expect(expired.isEmpty)
    }

    private func snapshot(_ json: String) throws -> ActivityBoxLiveSnapshot {
        try JSONDecoder().decode(ActivityBoxLiveSnapshot.self, from: Data(json.utf8))
    }
}

struct ActivityBoxLiveArchiveTests {
    @Test
    func legacyRecordedProtocolsLoadWithoutIntervalsOrKartChanges() throws {
        let data = Data("""
        {"id":"CA01330B-ABFC-43E8-8B60-9D52C9B53E61","title":"Финал",
         "firstObservedAt":0,"finishReceivedAt":45,
         "drivers":[{"name":"Аня","laps":[{"number":1,"time":32123,"receivedAt":36}]}]}
        """.utf8)
        let race = try JSONDecoder().decode(ActivityBoxObservedRace.self, from: data)
        #expect(race.track == .premium)
        #expect(race.details.drivers.first?.lapResults.first?.time == 32123)
        #expect(race.details.drivers.first?.lapResults.first?.interval == nil)
        #expect(race.details.kartChanges.isEmpty)
    }

    @Test
    func acceptsTheProvidersEmptyWaitingPacketButNotAnErrorObject() throws {
        let snapshot = try #require(ActivityBoxLiveSnapshot.decode(Data(" { } ".utf8)))
        let race = snapshot.race(at: .now)
        #expect(race.flag == .waiting)
        #expect(race.drivers.isEmpty)
        #expect(ActivityBoxLiveSnapshot.decode(Data(#"{"error":"unavailable"}"#.utf8)) == nil)
    }

    @Test
    func savesOneObservedFinishWithTheProvidersGapsAndTheLapReceiptTimes() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "archive.json")
        let store = ActivityBoxLiveArchiveStore(archiveURL: url)
        let now = Date(timeIntervalSince1970: 1_796_400_000)
        let waiting = LiveRace(name: "", drivers: [], flag: .waiting)
        let start = try snapshot("""
        {"S":1,"N":"[HEAT] 42","T":1796401000,"D":[
          {"D":11,"N":"Саша","K":"8","P":2,"L":0},{"D":22,"N":"Ира","K":"5","P":1,"L":0}]}
        """, at: now)
        let middle = try snapshot("""
        {"S":1,"N":"[HEAT] 42","T":1796401000,"D":[
          {"D":11,"N":"Саша","K":"8","P":2,"L":1,"T":31500,"B":31500,"G":"+0.250"},
          {"D":22,"N":"Ира","K":"5","P":1,"L":1,"T":31250,"B":31250}]}
        """, at: now.addingTimeInterval(34))
        let finish = try snapshot("""
        {"S":4,"N":"[HEAT] 42","T":1796401000,"D":[
          {"D":11,"N":"Саша","K":"9","P":2,"L":2,"T":32000,"B":31500,"A":31750,"G":"+1.300"},
          {"D":22,"N":"Ира","K":"5","P":1,"L":2,"T":30900,"B":30900,"A":31075}]}
        """, at: now.addingTimeInterval(69))
        await store.observe(finish, on: .premium, at: now)
        #expect(await store.recordedRaces(on: .premium).isEmpty)

        await store.observe(waiting, on: .premium, at: now)
        await store.observe(start, on: .premium, at: now.addingTimeInterval(1))
        await store.observe(middle, on: .premium, at: now.addingTimeInterval(34))
        // The same timing identifiers can be used at two venues independently.
        await store.observe(start, on: .narvskaya, at: now.addingTimeInterval(2))
        await store.observe(finish, on: .narvskaya, at: now.addingTimeInterval(68))
        await store.beginConnection(on: .premium)
        await store.observe(finish, on: .premium, at: now.addingTimeInterval(69))
        await store.observe(finish, on: .premium, at: now.addingTimeInterval(70))

        let reopened = ActivityBoxLiveArchiveStore(archiveURL: url)
        let entries = await reopened.recordedRaces(on: .premium)
        #expect(entries.count == 1)
        let narvskaya = await reopened.recordedRaces(on: .narvskaya)
        #expect(narvskaya.count == 1)
        #expect(narvskaya.first?.track == .narvskaya)
        #expect(narvskaya.first?.startReceivedAt == nil)
        #expect(narvskaya.first?.drivers.last?.laps.isEmpty == true)
        #expect(await reopened.recordedRaces(on: .drive).isEmpty)
        let race = try #require(entries.first)
        #expect(race.matches("  саша "))
        #expect(race.matches(" 42 "))
        #expect(!race.matches("Другой пилот"))
        #expect(race.startedAt == nil)
        #expect(race.startReceivedAt == now.addingTimeInterval(1))
        #expect(race.finishReceivedAt == now.addingTimeInterval(69))
        let driver = try #require(race.drivers.last)
        #expect(driver.gap == "+1.300")
        #expect(driver.interval == "+1.300")
        #expect(driver.laps.map(\.time) == [31500, 32000])
        #expect(driver.laps.map(\.kart) == ["8", nil])
        #expect(race.details.drivers.last?.lapResults.first?.recordedAt == nil)
        #expect(race.details.drivers.last?.lapResults.first?.gap == "+0.250")
        #expect(race.details.drivers.last?.lapResults.first?.interval == "+0.250")
        #expect(race.bestLapByKart == ["5": 30900, "8": 31500])
        let kartHistory = await reopened.archivedKartStatistics(on: .premium)
        #expect(kartHistory.first { $0.id == "5" }?.bestLap == 30900)
        #expect(kartHistory.first { $0.id == "5" }?.heatCount == 1)
        #expect(kartHistory.contains { $0.id == "9" } == false)
        #expect(await reopened.archivedKartStatistics(on: .narvskaya).isEmpty)
        let finishes = await reopened.kartHistory(for: "5", on: .premium)
        #expect(finishes.map(\.id) == [race.id])
        #expect(finishes.map(\.bestLap) == [30900])
        #expect(finishes.first?.date == race.firstObservedAt)
        #expect(await reopened.kartHistory(for: "5", on: .narvskaya).isEmpty)
        #expect(await reopened.kartHistory(for: "9", on: .premium).isEmpty)
        #expect(race.details.kartChanges.count == 1)
        let change = try #require(race.details.kartChanges.first)
        #expect(change.driver == "Саша")
        #expect(change.previousKart == "8")
        #expect(change.nextKart == "9")
        #expect(change.lap == 2)
        #expect(change.receivedAt == now.addingTimeInterval(69))
    }

    @Test
    func doesNotAssignAnUnrelatedFinishToAnObservedRaceWithTheSameTitle() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = ActivityBoxLiveArchiveStore(archiveURL: directory.appending(path: "archive.json"))
        let now = Date(timeIntervalSince1970: 1_796_400_000)
        let start = try snapshot(#"{"S":1,"N":"Заезд","T":1796400000,"D":[{"D":11,"L":1}]}"#, at: now)
        let finish = try snapshot(#"{"S":4,"N":"Заезд","T":1796400000,"D":[{"D":22,"L":2}]}"#, at: now)
        await store.observe(start, on: .premium, at: now)
        await store.observe(finish, on: .premium, at: now.addingTimeInterval(30))
        #expect(await store.recordedRaces(on: .premium).isEmpty)
    }

    private func snapshot(_ json: String, at now: Date) throws -> LiveRace {
        try #require(ActivityBoxLiveSnapshot.decode(Data(json.utf8))).race(at: now)
    }
}

struct DriverDisplayTests {
    @Test func displayPresetsAndCustomFields() {
        for layout in DisplayLayout.allCases {
            #expect(Set(layout.defaults).count == layout.defaults.count)
            #expect(layout.fields("") == layout.defaults)
            for field in layout.defaults {
                #expect(DisplayReadings.sample.value(field)?.0.isEmpty == false)
            }
        }
        #expect(DisplayLayout.split.fields("kart,position") == [.kart, .position])
        #expect(DisplayLayout.split.fields("last,last") == DisplayLayout.split.defaults)
    }

    @Test func finishUsesFastestValidLapAcrossTheBoard() {
        let driver = LiveDriver(id: "1", bestLap: 32_500)
        let race = LiveRace(name: "Heat", drivers: [
            driver, LiveDriver(id: "2", bestLap: 0), LiveDriver(id: "3", bestLap: 32_100)
        ], flag: .finished)
        let results = DisplayReadings.finish(driver: driver, race: race, previous: nil)
        #expect(results.value(.raceBest)?.0 == "32.100")
        #expect(results.value(.raceDelta)?.0 == "+0.400")
        #expect(results.value(.average)?.0 == nil)
        #expect(!DisplayLayout.driving.contains(.finish))
        #expect(DisplayLayout.finish.fields("kart,position,laps,last") == [.kart, .position, .laps, .last])
        #expect(DisplayLayout.finish.fields("progress,position,laps,last") == DisplayLayout.finish.defaults)
    }

    @Test func displayUsesOnlyAvailableMeasurements() {
        let readings = DisplayReadings(driver: LiveDriver(id: "1", lastLap: 32000, bestLap: 0),
                                       previous: 32500, progress: nil, highlight: nil)
        #expect(readings.value(.delta)?.0 == "−0.500")
        for field in [DisplayField.toBest, .best, .position, .leader, .progress, .average] {
            #expect(readings.value(field)?.0 == nil)
        }
    }

    @Test func consecutiveLapsAndMissingPackets() {
        let now = Date.now
        var state = DriverDisplayLaps()
        var row = LiveDriver(id: "1", laps: 3, lastLap: 32_500, bestLap: 32_400)
        state.update(row, at: now)
        #expect(state.delta == nil)
        row.laps = 4
        row.lastLap = 32_200
        row.bestLap = 32_200
        state.update(row, at: now)
        #expect(state.delta == -300)
        #expect(state.record)
        state.update(row, at: now.addingTimeInterval(2))
        #expect(state.passing == now)
        row.laps = 5
        state.update(row, at: now)
        #expect(state.delta == 0)
        #expect(!state.record)
        row.laps = 7
        row.lastLap = 34_000
        state.update(row, at: now)
        #expect(state.delta == nil)
        #expect(state.passing == nil)
        state.update(nil, at: now)
        #expect(state.last == nil)
    }

    @Test func bindsToOneDriverAndRace() {
        let driver = LiveDriver(id: "kart:9:1", kart: "9")
        let race = LiveRace(id: "first", name: "Heat", drivers: [driver])
        let target = DriverDisplayTarget(driver: driver, race: race, origin: .activityBox)
        let moved = LiveDriver(id: "kart:9:2", kart: "9")
        #expect(target.resolve(LiveRace(id: "first", name: "Heat", drivers: [moved]), origin: .activityBox) == moved)
        #expect(target.resolve(LiveRace(id: "first", name: "Heat", drivers: [moved, driver]), origin: .activityBox) == nil)
        #expect(target.resolve(LiveRace(id: "next", name: "Heat", drivers: [driver]), origin: .activityBox) == nil)
        #expect(target.resolve(race, origin: .standard) == nil)
    }
}

struct LiveBoardLinkTests {
    private let first = LiveDriver(id: "ab1", name: "Alex", kart: "5", bestLap: 32001)
    private let second = LiveDriver(id: "ab2", name: "Alex", kart: "7", bestLap: 32101)
    private let archive = LiveRace(id: "100", name: "Heat", drivers: [
        LiveDriver(id: "13", name: "Alex", kart: "7", bestLap: 32101),
        LiveDriver(id: "17", name: " ALEX ", kart: "5", bestLap: 32001)
    ])

    @Test func staleBoardAndDifferentRaceAreRejected() {
        var links = LiveBoardLinks()
        var other = second
        other.bestLap = 32102
        links.update(primary: LiveRace(id: "one", name: "", drivers: [first, other]), secondary: archive, track: .premium)
        #expect(links.count == 0)
        links.update(primary: LiveRace(id: "one", name: "", drivers: [first, second]), secondary: archive, track: .premium)
        #expect(links.count == 2)
        #expect(links.heatID == "100")
        #expect(links.pilot(for: first, in: "one")?.reference.id == 17)
        #expect(links.pilot(for: second, in: "one")?.reference.id == 13)
        #expect(links.pilot(for: first, in: "two") == nil)
        other.bestLap = 31999
        links.update(primary: LiveRace(id: "one", name: "", drivers: [first, other]), secondary: archive, track: .premium)
        #expect(links.pilot(for: other, in: "one")?.reference.id == 13)
        other.kart = "8"
        #expect(links.pilot(for: other, in: "one") == nil)
        links.update(primary: LiveRace(id: "two", name: "", drivers: [first, other]), secondary: archive, track: .premium)
        #expect(links.heatID == nil)
        #expect(links.count == 0)
    }

    @Test func duplicateResultsCannotConfirmAProfile() {
        var links = LiveBoardLinks()
        let ambiguous = LiveRace(id: "100", name: "", drivers: archive.drivers + [LiveDriver(id: "19", name: "Alex", kart: "5", bestLap: 32001)])
        links.update(primary: LiveRace(id: "one", name: "", drivers: [first, second]), secondary: ambiguous, track: .revo)
        #expect(links.count == 0)
        links.update(primary: LiveRace(id: "one", name: "", drivers: [first]), secondary: archive, track: .revo)
        #expect(links.count == 0)
    }

    @Test func scheduledTimeIsOnlyUsedForRankings() throws {
        let data = Data(#"{"S":1,"T":1797674400,"D":[{"D":1,"L":20}]}"#.utf8)
        let race = try #require(ActivityBoxLiveSnapshot.decode(data)).race(at: Date(timeIntervalSince1970: 1797665800))
        #expect(race.startedAt == nil)
        #expect(race.rankingSlot == Date(timeIntervalSince1970: 1797663600))
    }

    @Test func finishDirectlyFollowedByStartIsObserved() async {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        let now = Date.now
        let finished = LiveRace(id: "a", name: "", drivers: [first], flag: .finished)
        let start = LiveRace(id: "b", name: "", drivers: [LiveDriver(id: "3", laps: 0)], flag: .running)
        _ = await store.observe(finished, on: .pulkovo, at: now)
        let signal = now.addingTimeInterval(5)
        #expect(await store.observe(start, on: .pulkovo, at: signal) == signal)
        _ = await store.observe(finished, on: .revo, at: now)
        await store.beginConnection(on: .revo)
        #expect(await store.observe(start, on: .revo, at: signal) == nil)
    }
}

private extension EngineerAudioSession {
    static func stub(_ ports: @escaping () -> [AVAudioSession.Port]) -> Self {
        .init(outputPorts: ports, activate: {}, deactivate: {}, makeUtterance: { _, _ in nil })
    }
}

struct PersonalRaceTests {
    private let driver = LiveDriver(id: "71", position: 2, name: "Alex", kart: "9", laps: 6,
                                    bestLap: 32005, activityBoxPersonID: "123")

    private func sample(_ row: LiveDriver, heat: String = "12", flag: LiveRace.Phase = .running) -> PersonalRace {
        let board = LiveRace(id: heat, name: "Heat", drivers: [row], flag: flag)
        return PersonalRace(scope: .init(track: .premium, api: .activityBox, signedIntoActivityBox: true),
                            driver: row, race: board, origin: .activityBox, received: .now)
    }

    #if DEBUG
    @MainActor @Test func engineerJournalExplainsMissedLapsWithoutRecordingDriverOrRepeatingTheBlock() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let journal = EngineerJournal(defaults: defaults)
        var ports: [AVAudioSession.Port] = [.builtInSpeaker]
        let engineer = RaceEngineer(settings: .init(), audio: .stub { ports }, journal: journal)
        let baseline = sample(driver)
        engineer.start(baseline)
        for _ in 0..<20 { engineer.observe(baseline) }
        let next = LiveDriver(id: "71", position: 2, name: "Private Racer", kart: "9", laps: 7,
                              lastLap: 32005, bestLap: 32005, activityBoxPersonID: "123")
        engineer.observe(sample(next))
        let report = journal.report
        #expect(report.components(separatedBy: "blocked headphones required").count == 2)
        #expect(report.contains("lap=7") && report.contains("announce=true"))
        #expect(report.contains("skipped, audio blocked"))
        #expect(!report.contains("Private Racer") && !report.contains("Alex"))
        ports = [.bluetoothA2DP]
        engineer.observe(sample(next))
        ports = [.builtInSpeaker]
        engineer.observe(sample(next))
        #expect(journal.report.components(separatedBy: "blocked headphones required").count == 3)
    }

    @MainActor @Test func activityJournalSeparatesBoardAndSystemExpiryWithoutPilotData() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let journal = EngineerJournal(defaults: defaults)
        let live = RaceActivitySnapshot(sample(driver), showName: true)
        let now = live.state.updatedAt
        for _ in 0..<10 {
            journal.activity(live.state, previousStale: true, deadline: now.addingTimeInterval(-2), now: now)
        }
        journal.activity(live.reporting(.stale).state, previousStale: false, deadline: live.state.staleDate, now: now)
        let report = journal.report
        #expect(report.components(separatedBy: "Live Activity:").count == 3)
        #expect(report.contains("feed=live previousOSStale=true lap=6 age=0s previousExpiresIn=-2s"))
        #expect(report.contains("feed=stale previousOSStale=false"))
        #expect(!report.contains("Alex"))
        journal.clear()
        journal.activity(live.reporting(.stale).state, previousStale: false, deadline: nil, now: now)
        #expect(journal.report.contains("previousExpiresIn=none"))
    }

    @MainActor @Test func engineerJournalSeparatesInterruptionAndActivationError() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let journal = EngineerJournal(defaults: defaults)
        let audio = EngineerAudioSession(outputPorts: { [.bluetoothA2DP] }, activate: {
            throw NSError(domain: "TestAudio", code: 73, userInfo: [NSLocalizedDescriptionKey: "private details"])
        }, deactivate: {})
        let engineer = RaceEngineer(settings: .init(), audio: audio, journal: journal)
        engineer.start(sample(driver))
        engineer.handleInterruption(began: true, resume: false)
        engineer.handleInterruption(began: false, resume: true)
        #expect(journal.report.contains("blocked interruption"))
        #expect(journal.report.components(separatedBy: "activation failed TestAudio code=73").count == 3)
        #expect(!journal.report.contains("private details"))
    }

    @Test func preparedVoiceCoversRaceMessagesWithOnlyEssentialClips() throws {
        for language in ["ru", "en"] {
            var settings = EngineerSettings()
            settings.language = language
            settings.delta = true
            let phrases = EngineerPhrases(settings: settings)
            let clips = Dictionary(uniqueKeysWithValues: phrases.essentialVocabulary.map {
                ($0, EngineerClip(rate: 1_000, samples: [1]))
            })
            #expect(phrases.waiting == (language == "ru" ? "Жду ваш заезд" : "Waiting for your race"))
            #expect(phrases.introduction == (language == "ru" ? "Гоночный инженер на связи" : "Race engineer online"))
            #expect(EngineerClip.assemble(phrases.introduction, from: clips) != nil)
            var row = driver
            row.position = 12
            row.lastLap = 32_040
            for precision in EngineerTimeFormat.Precision.allCases {
                settings.timeFormat.precision = precision
                let spoken = EngineerPhrases(settings: settings)
                for previous in [30_000, 32_500] {
                    for remaining in [1, 2] {
                        let text = try #require(spoken.lap(row, previous: previous, record: true, remaining: remaining))
                        #expect(EngineerClip.assemble(text, from: clips) != nil)
                    }
                }
                #expect(EngineerClip.assemble(spoken.finish(row), from: clips) != nil)
            }
            #expect(EngineerClip.assemble("Unknown 1.", from: clips) == nil)
        }
    }

    @Test func preparedVoiceKeepsDigitOrderAndRejectsEmptyOrMismatchedAudio() throws {
        let digits = (0...9).map { (String($0), EngineerClip(rate: 1_000, samples: [Float($0 + 1)])) }
        var clips = Dictionary(uniqueKeysWithValues: digits)
        let assembled = try #require(EngineerClip.assemble("32 0 4.", from: clips))
        #expect(assembled.samples.filter { $0 != 0 } == [4, 3, 1, 5])
        clips["4"] = EngineerClip(rate: 8_000, samples: [1])
        #expect(EngineerClip.assemble("0 4.", from: clips) == nil)
        #expect(EngineerClip(rate: 1_000, samples: [0, 0, 0]).trimmed() == nil)
    }

    @MainActor @Test func widgetUsesLiveLapEstimateAndClearsItAfterTheFinish() throws {
        let board = LiveTimingModel()
        let start = Date.now
        let test = EngineerTestRace(scope: sample(driver).scope, start: start)
        var first = test.sample(at: start)
        board.simulate(first)
        first.lapInterval = board.lapInterval(for: first.driver)
        #expect(first.state.lapInterval == start...start.addingTimeInterval(30))

        var next = test.sample(at: start.addingTimeInterval(31))
        board.simulate(next)
        next.lapInterval = board.lapInterval(for: next.driver)
        let range = try #require(next.state.lapInterval)
        #expect(range.lowerBound == start.addingTimeInterval(29))
        #expect(range.upperBound == start.addingTimeInterval(58))
        let data = try JSONEncoder().encode(next.state)
        #expect(try JSONDecoder().decode(RaceActivityAttributes.ContentState.self, from: data).lapInterval == range)
        var finished = test.sample(at: start.addingTimeInterval(720))
        finished.lapInterval = range
        #expect(finished.state.lapInterval == nil)
    }

    @Test func simulatedRaceDefaultsToAudioAndAllowsTaskComparison() {
        let scope = sample(driver).scope
        let now = Date.now
        #expect(EngineerTestRace(scope: scope, start: now).audioOnly)
        #expect(!EngineerTestRace(scope: scope, start: now, audioOnly: false).audioOnly)
    }

    @Test func simulatedRaceRunsThroughTheNormalEngineerAndFinishesOnce() {
        let start = Date.now
        let test = EngineerTestRace(scope: sample(driver).scope, start: start)
        let initial = test.sample(at: start)
        var radio = RaceAnnouncements()
        let settings = EngineerSettings()
        let work = RaceWorkProgress(initial)
        radio.start(initial, settings: settings)
        #expect(initial.driver.laps == 0)
        #expect(work.total == 721)
        var cues = 0
        for seconds in stride(from: 3, through: 720, by: 3) {
            let entry = test.sample(at: start.addingTimeInterval(Double(seconds)))
            #expect(entry.continuesEngineer(for: initial))
            #expect(work.completed(entry) == (seconds == 720 ? work.total : Int64(seconds)))
            if radio.next(entry, settings: settings) != nil { cues += 1 }
            #expect(cues == seconds / 30)
        }
        let after = test.sample(at: start.addingTimeInterval(750))
        #expect(after.driver.laps == 24)
        #expect(after.state.finished)
        #expect(radio.entry == nil)
        #expect(radio.next(after, settings: settings) == nil)
    }

    @MainActor @Test func randomNextHeatSkipsCurrentRaceAndKeepsOneDriverAndAudio() throws {
        var settings = EngineerSettings()
        settings.automaticStart = false
        var opened = 0
        var closed = 0
        let audio = EngineerAudioSession(outputPorts: { [.headphones] }, activate: { opened += 1 }, deactivate: { closed += 1 },
                                         makeUtterance: { _, _ in nil })
        let engineer = RaceEngineer(settings: settings, audio: audio)
        let monitor = PersonalRaceMonitor(engineer: engineer)
        let board = monitor.board(.premium)
        let original = sample(driver)
        board.simulate(original)
        monitor.waitForNextHeat(in: original.scope)
        #expect(engineer.waitingFor?.waitsForNextHeat == true)
        let waiting = try #require(monitor.liveActivity)
        #expect(waiting.state.waiting == true && waiting.state.kart == nil)
        #expect(engineer.requestedRace(in: [original], profile: nil) == nil)
        for flag in [LiveRace.Phase.running, .paused, .running, .finished, .waiting] {
            board.simulate(sample(driver, flag: flag))
            #expect(!monitor.startWaitingRace(original, profile: nil))
        }
        let next = sample(driver, heat: "next")
        let rival = LiveDriver(id: "81", name: "Rival", kart: "4", laps: 0)
        func packet(_ rows: [LiveDriver], age: Double = 0) -> PersonalRace {
            PersonalRace(scope: next.scope, driver: driver, race: LiveRace(id: "next", name: "Heat", drivers: rows, flag: .running),
                         origin: .activityBox, received: Date.now.addingTimeInterval(-age))
        }
        board.simulate(packet([]))
        #expect(!monitor.startNextHeatIfReady())
        board.simulate(packet([driver], age: 100))
        #expect(!monitor.startNextHeatIfReady())
        board.simulate(packet([rival, driver]))
        #expect(monitor.startWaitingRace(nil, profile: nil))
        let picked = try #require(engineer.selectedEntry)
        #expect([driver.id, rival.id].contains(picked.driver.id))
        let following = try #require(monitor.liveActivity)
        #expect(following.canUpdate(waiting.attributes, previous: waiting.state))
        #expect(following.state.driverName == picked.driver.name && following.state.kart == picked.driver.kart)
        #expect(engineer.waitingFor == nil && monitor.current == nil)
        #expect(opened == 1 && closed == 0)
        board.simulate(packet([driver, rival]))
        #expect(!monitor.startNextHeatIfReady())
        #expect(board.follow(picked)?.driver.id == picked.driver.id)
        monitor.stopEngineer()
        #expect(closed == 1)
    }

    @MainActor @Test func randomNextHeatRecognizesNewSlotAndCanBeCancelled() {
        let engineer = RaceEngineer(settings: .init(), audio: .stub { [.headphones] })
        let monitor = PersonalRaceMonitor(engineer: engineer)
        let board = monitor.board(.premium)
        let start = Date.now.addingTimeInterval(-300)
        func packet(_ heat: String, slot: Date) -> PersonalRace {
            let item = sample(driver, heat: heat)
            var race = item.race
            race.startedAt = slot
            return PersonalRace(scope: item.scope, driver: item.driver, race: race, origin: item.origin, received: .now)
        }
        board.simulate(packet("first", slot: start))
        monitor.waitForNextHeat(in: sample(driver).scope)
        board.simulate(packet("renamed", slot: start))
        #expect(!monitor.startNextHeatIfReady())
        let fallback = packet("public-board", slot: start)
        board.simulate(PersonalRace(scope: fallback.scope, driver: driver, race: fallback.race, origin: .standard, received: .now))
        #expect(!monitor.startNextHeatIfReady())
        board.simulate(packet("first", slot: .now))
        #expect(monitor.startNextHeatIfReady())
        monitor.stopEngineer()
        monitor.waitForNextHeat(in: sample(driver).scope)
        engineer.cancelWait()
        board.simulate(packet("another", slot: .now))
        #expect(!monitor.startNextHeatIfReady())
    }

    @MainActor @Test func delayedGridKeepsTheAudioSessionAndReportsConnectivity() {
        let start = Date.now.addingTimeInterval(60)
        let race = EngineerTestRace(scope: sample(driver).scope, start: start)
        #expect(race.sample(at: .now).race.drivers.isEmpty)
        #expect(!race.sample(at: start.addingTimeInterval(-1)).canStartEngineer)
        let first = race.sample(at: start)
        #expect(first.canStartEngineer)
        var settings = EngineerSettings()
        settings.language = "ru"
        var cues: [String] = []
        var activations = 0
        var releases = 0
        let audio = EngineerAudioSession(outputPorts: { [.headphones] }, activate: { activations += 1 }, deactivate: { releases += 1 },
                                         makeUtterance: { _, text in cues.append(text); return nil })
        let engineer = RaceEngineer(settings: settings, audio: audio)
        let request = EngineerRequest(scope: race.scope, profile: .simulation)
        engineer.waitForMe(request)
        engineer.reportWaiting(connected: false, now: .now)
        engineer.reportWaiting(connected: true, now: start.addingTimeInterval(-10))
        #expect(cues == ["Жду ваш заезд", "Жду появления на табло"])
        engineer.start(first)
        #expect(activations == 1 && releases == 0)
        engineer.reportWaiting(connected: false, now: start.addingTimeInterval(50))
        #expect(cues.count == 2)
        engineer.stop()
        #expect(releases == 1)
    }

    @MainActor @Test func waitingCueUsesTheEngineerRouteAndPlaysOncePerRequest() {
        var settings = EngineerSettings()
        settings.language = "ru"
        var ports: [AVAudioSession.Port] = [.builtInSpeaker]
        var cues: [String] = []
        var audio = EngineerAudioSession.stub { ports }
        audio.makeUtterance = { _, text in
            cues.append(text)
            return nil
        }
        let engineer = RaceEngineer(settings: settings, audio: audio)
        let request = EngineerRequest(scope: sample(driver).scope, profile: .activityBox("123"))
        engineer.waitForMe(request)
        #expect(cues.isEmpty && engineer.waitingFor == request)
        engineer.cancelWait()
        ports = [.bluetoothA2DP]
        engineer.waitForMe(request)
        engineer.waitForMe(request)
        #expect(cues == ["Жду ваш заезд"])
        #expect(engineer.entry == nil)
        engineer.cancelWait()
        engineer.waitForMe(request)
        #expect(cues.count == 2)
        engineer.cancelWait()

        ports = [.builtInSpeaker]
        settings.headphonesOnly = false
        settings.language = "en"
        let speaker = RaceEngineer(settings: settings, audio: audio)
        speaker.waitForMe(request)
        #expect(cues.count == 3 && cues.last == "Waiting for your race")
    }

    @MainActor @Test func pendingEngineerStartsOnceForMyFreshRaceEvenWithAutoStartOff() {
        var settings = EngineerSettings()
        settings.automaticStart = false
        settings.finish = false // Keep the state transition test independent of system voices.
        let engineer = RaceEngineer(settings: settings, audio: .stub { [.headphones] })
        let race = sample(driver)
        let request = EngineerRequest(scope: race.scope, profile: .activityBox("123"))
        engineer.waitForMe(request)
        #expect(engineer.entry == nil)
        #expect(engineer.requestedRace(in: [], profile: request) == nil)
        for flag in [LiveRace.Phase.waiting, .finished, .paused, .stopped, .snapshot] {
            #expect(engineer.requestedRace(in: [sample(driver, flag: flag)], profile: request) == nil)
        }
        #expect(engineer.requestedRace(in: [race], profile: request, now: race.received.addingTimeInterval(95)) == nil)
        #expect(engineer.waitingFor == request)
        let monitor = PersonalRaceMonitor(engineer: engineer)
        #expect(engineer.monitoredTrack == .premium)
        #expect(!monitor.startWaitingRace(nil, profile: request))
        monitor.board(.premium).simulate(race)
        #expect(monitor.startWaitingRace(race, profile: request))
        #expect(monitor.current?.sameEntry(as: race) == true)
        #expect(engineer.monitoredTrack == .premium)
        #expect(engineer.waitingFor == nil)
        #expect(!engineer.startedAutomatically && engineer.selectedEntry == nil)
        #expect(engineer.entry?.sameEntry(as: race) == true)
        engineer.observe(sample(driver, flag: .finished))
        #expect(engineer.entry == nil)
        let next = sample(driver, heat: "next")
        #expect(engineer.requestedRace(in: [next], profile: request) == nil)
        #expect(!engineer.shouldAutoStart(next))
    }

    @MainActor @Test func waitingForMyClubBlocksOtherStartsAndDoesNotFollowAChangedAccount() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = PilotLibrary(defaults: defaults)
        let primo = PrimoSession()
        let engineer = RaceEngineer(settings: .init(), audio: .stub { [.headphones] })
        let race = sample(driver)
        func profile() -> EngineerRequest? { .own(in: race.scope, library: library, primo: primo) }
        #expect(profile() == nil)
        let account = try JSONDecoder().decode(ActivityBoxProfile.self, from: Data(#"{"personId":"123","name":"Alex"}"#.utf8))
        library.setActivityBoxAccount(account, on: .premium)
        let request = try #require(profile())
        engineer.waitForMe(request)
        let other = PersonalRace(scope: .init(track: .revo, api: .activityBox, signedIntoActivityBox: true),
                                 driver: driver, race: race.race, origin: .activityBox, received: .now)
        #expect(engineer.requestedRace(in: [other], profile: request) == nil)
        #expect(!engineer.shouldAutoStart(other))
        #expect(engineer.requestedRace(in: [other, race], profile: request)?.id == .premium)
        let changed = EngineerRequest(scope: race.scope, profile: .activityBox("456"))
        #expect(engineer.requestedRace(in: [race], profile: changed) == nil)
        #expect(engineer.waitingFor == nil)
        engineer.waitForMe(request)
        library.setActivityBoxSession(false, on: .premium)
        #expect(engineer.requestedRace(in: [race], profile: profile()) == nil)
        #expect(engineer.waitingFor == nil)
        engineer.waitForMe(request)
        engineer.cancelWait()
        #expect(engineer.shouldAutoStart(other))
    }

    @Test func widgetStatsPersistOnlyTheLatestClubAndClearOnLogout() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profile = PrimoMemberProfile(nickname: "private-name", portrait: nil, skill: nil, skillPoints: nil,
                                         distance: nil, lapCount: "128", sessions: "7", races: "9", lastRank: nil,
                                         lastBestLap: 23_012, lastLaps: [], historyPageSize: nil)
        let stats = ClubWidgetStats(club: "Primo Karting", primo: profile)
        #expect(stats.lastSession && stats.best == "23.012" && stats.races == "9" && stats.laps == "128")
        #expect(ClubWidgetStats.save(stats, to: defaults))
        #expect(!ClubWidgetStats.save(stats, to: defaults))
        let data = try #require(defaults.data(forKey: ClubWidgetStats.key))
        #expect(!String(decoding: data, as: UTF8.self).contains("private-name"))
        let empty = ClubWidgetStats(club: "Drive")
        #expect(ClubWidgetStats.save(empty, to: defaults))
        #expect(ClubWidgetStats.read(from: defaults) == empty && !empty.hasStats)
        #expect(ClubWidgetStats.save(nil, to: defaults))
        #expect(ClubWidgetStats.read(from: defaults) == nil)
    }

    @MainActor @Test func activityFollowsSelectedDriverThroughFinishWithNoPersonalMatch() throws {
        let monitor = PersonalRaceMonitor(engineer: RaceEngineer(settings: .init(), audio: .stub { [.headphones] }))
        let board = monitor.board(.premium)
        var row = driver
        row.lapStartedAt = .now
        row.averageLap = 32_000
        board.simulate(sample(row))
        #expect(monitor.startSelectedEngineer(sample(row)))
        let first = try #require(monitor.liveActivity)
        #expect(first.state.driverName == "Alex" && first.state.kart == "9")
        #expect(first.state.lapInterval?.lowerBound == row.lapStartedAt)
        row.position = 1
        row.laps = 7
        let crossing = sample(row)
        board.simulate(crossing)
        // The card can refresh between the crossing and the next speech poll.
        let early = try #require(monitor.liveActivity)
        #expect(early.state.updatedAt == crossing.received && early.state.laps == 7)
        #expect(early.state.driverName == "Alex" && early.state.position == 1)
        #expect(early.state.status(stale: true, at: crossing.received) == .live)
        _ = monitor.updateForegroundEngineer()
        #expect(monitor.liveActivity?.state.position == 1 && monitor.liveActivity?.state.laps == 7)
        board.simulate(sample(row, flag: .finished))
        let final = try #require(monitor.updateForegroundEngineer())
        #expect(final.state.finished && final.state.driverName == "Alex")
        #expect(final.state.lapInterval == nil && monitor.current == nil && monitor.engineer.entry == nil)
    }

    @MainActor @Test func activityPrefersEngineerToOwnRaceAndRestoresPersonalCardOnStop() throws {
        let monitor = PersonalRaceMonitor(engineer: RaceEngineer(settings: .init(), audio: .stub { [.headphones] }))
        let board = monitor.board(.premium)
        board.simulate(sample(driver))
        monitor.startFromWatch(sample(driver))
        monitor.stopEngineer()
        let own = try #require(monitor.liveActivity)
        #expect(own.state.driverName == nil)
        let other = LiveDriver(id: "81", name: "Alex", kart: "4", laps: 2)
        board.simulate(sample(other))
        #expect(monitor.startSelectedEngineer(sample(other)))
        #expect(monitor.liveActivity?.state.driverName == "Alex")
        #expect(monitor.liveActivity?.state.kart == "4" && monitor.current?.driver.kart == "9")
        monitor.stopEngineer()
        // The last timing packet contained just the other driver. Keep our own card
        // marked stale until the board actually shows our kart again.
        let restored = try #require(monitor.liveActivity)
        #expect(restored.attributes.matches(own.attributes))
        #expect(restored.state.kart == "9" && restored.state.driverName == nil)
        #expect(restored.state.outdated == true && restored.state.lapInterval == nil)
        let recovered = sample(driver)
        board.simulate(recovered)
        let refreshed = try #require(monitor.liveActivity)
        #expect(refreshed.state.updatedAt == recovered.received && refreshed.state.outdated == nil)
        #expect(refreshed.state.kart == own.state.kart && refreshed.state.driverName == nil)
        let verified = try #require(board.follow(recovered))
        #expect(refreshed.state == RaceActivitySnapshot(verified).state)
    }

    @MainActor @Test func activityCanTransitionFromWaitingOnlyWithinItsClubAndThenOnlyUpdateThatHeat() throws {
        let engineer = RaceEngineer(settings: .init(), audio: .stub { [.headphones] })
        let monitor = PersonalRaceMonitor(engineer: engineer)
        engineer.waitForMe(.init(scope: sample(driver).scope, profile: .activityBox("456")))
        let waiting = try #require(monitor.liveActivity)
        #expect(waiting.state.waiting == true && waiting.state.kart == nil && waiting.state.driverName == nil)
        let other = RaceActivitySnapshot(waitingAt: .revo)
        let running = RaceActivitySnapshot(sample(driver), showName: true)
        #expect(!running.canUpdate(other.attributes, previous: other.state))
        #expect(running.canUpdate(waiting.attributes, previous: waiting.state))
        #expect(running.canUpdate(waiting.attributes, previous: running.state))
        let next = RaceActivitySnapshot(sample(driver, heat: "next"))
        #expect(!next.canUpdate(waiting.attributes, previous: running.state))
        let data = try JSONEncoder().encode(running.state)
        #expect(try JSONDecoder().decode(RaceActivityAttributes.ContentState.self, from: data) == running.state)
        engineer.cancelWait()
        #expect(monitor.liveActivity == nil)
    }

    @MainActor @Test func manualEngineerFollowsOnlyTheChosenDriverWithoutClaimingTheirProfile() throws {
        var settings = EngineerSettings()
        settings.automaticStart = false
        let engineer = RaceEngineer(settings: settings, audio: .stub { [.headphones] })
        let monitor = PersonalRaceMonitor(engineer: engineer)
        let board = monitor.board(.premium)
        board.simulate(sample(driver))
        let selection = try #require(board.engineerEntries().first)
        engineer.waitForMe(.init(scope: selection.scope, profile: .activityBox("456")))
        #expect(monitor.startSelectedEngineer(selection))
        #expect(engineer.waitingFor == nil)
        #expect(!engineer.startedAutomatically)
        #expect(engineer.selectedEntry?.driver.id == driver.id)
        #expect(monitor.current == nil)
        #expect(!monitor.startSelectedEngineer(selection))
        monitor.stopEngineer()
        #expect(engineer.entry == nil)
        #expect(engineer.selectedEntry == nil)
        board.simulate(sample(driver, heat: "next"))
        #expect(!monitor.startSelectedEngineer(selection))
        board.simulate(sample(driver, flag: .finished))
        #expect(board.engineerEntries().isEmpty)
        #expect(!monitor.startSelectedEngineer(selection))
        board.simulate(PersonalRace(scope: selection.scope, driver: driver, race: selection.race,
                                    origin: selection.origin, received: Date.now.addingTimeInterval(-100)))
        #expect(board.engineerEntries().isEmpty)
        #expect(!monitor.startSelectedEngineer(selection))
    }

    @MainActor @Test func disabledEngineerBlocksManualAndAutomaticStarts() throws {
        var settings = EngineerSettings()
        settings.enabled = false
        let saved = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(EngineerSettings.self, from: saved)
        #expect(!restored.enabled)
        let engineer = RaceEngineer(settings: restored, audio: .stub { [.headphones] })
        let race = sample(driver)
        #expect(!engineer.shouldAutoStart(race))
        engineer.start(race)
        #expect(engineer.entry == nil)
        let monitor = PersonalRaceMonitor(engineer: engineer)
        monitor.board(.premium).simulate(race)
        #expect(!monitor.startSelectedEngineer(race))
    }

    @Test func selectedPilotFollowsOnlyTheSelectedRaceAndRow() {
        let start = sample(driver)
        func update(_ entry: PersonalRace) -> PersonalRace? {
            start.selectedUpdate(scope: entry.scope, race: entry.race, origin: entry.origin, received: entry.received)
        }
        var row = driver
        row.laps = 7
        #expect(update(sample(row))?.driver.laps == 7)
        #expect(update(sample(row, flag: .finished))?.state.finished == true)
        #expect(update(sample(row, heat: "next")) == nil)
        #expect(update(sample(LiveDriver(id: "other", kart: "9"))) == nil)
        row.laps = 0
        #expect(update(sample(row)) == nil)
        row.laps = 7
        row.kart = "8"
        #expect(update(sample(row)) == nil)
    }
    #endif

    @Test func raceBannerFollowsTheClubAndHeatRatherThanLapUpdates() {
        let entry = sample(driver)
        #expect(entry.shouldShowBanner(visibleTrack: nil, dismissed: nil))
        #expect(entry.shouldShowBanner(visibleTrack: .revo, dismissed: nil))
        #expect(!entry.shouldShowBanner(visibleTrack: .premium, dismissed: nil))
        var next = driver
        next.laps = 7
        #expect(!sample(next).shouldShowBanner(visibleTrack: nil, dismissed: entry.bannerID))
        #expect(sample(next, heat: "next").shouldShowBanner(visibleTrack: nil, dismissed: entry.bannerID))
        #expect(!sample(next, flag: .finished).shouldShowBanner(visibleTrack: nil, dismissed: nil))
    }

    @Test func automaticStartDefaultsAndLegacySettings() throws {
        var defaults = EngineerSettings()
        #expect(defaults.enabled && defaults.automaticStart && defaults.headphonesOnly)
        defaults.automaticStart = false
        let saved = try JSONEncoder().encode(defaults)
        let restored = try JSONDecoder().decode(EngineerSettings.self, from: saved)
        #expect(!restored.automaticStart && restored.headphonesOnly)
        #expect(!restored.requiresHeadphones)
        var old = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        old.removeValue(forKey: "automaticStartPreference")
        old["frequency"] = 3
        let migrated = try JSONDecoder().decode(EngineerSettings.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(migrated.enabled && migrated.automaticStart && migrated.requiresHeadphones && migrated.frequency == 3)
    }

    @Test func announcementsNeedNewBaselineForEachRace() throws {
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(EngineerSettings())) as? [String: Any])
        old["enabled"] = true
        old["frequency"] = 2
        let settings = try JSONDecoder().decode(EngineerSettings.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(settings.frequency == 2)
        var events = RaceAnnouncements()
        #expect(events.next(sample(driver), settings: settings) == nil)
        #expect(events.entry == nil)
        events.start(sample(driver), settings: settings)
        #expect(events.entry != nil)
        #expect(events.next(sample(driver, heat: "next"), settings: settings) == nil)
        #expect(events.entry == nil)
        var next = driver
        next.laps = 7
        #expect(events.next(sample(next, heat: "next"), settings: settings) == nil)
        next.laps = 8
        #expect(events.next(sample(next, heat: "next"), settings: settings) == nil)
        events.start(sample(next, flag: .finished), settings: settings)
        #expect(events.entry == nil)
    }

    @MainActor @Test func engineerWaitsForHeadphonesAndResumesWithoutRestarting() {
        var ports: [AVAudioSession.Port] = [.builtInSpeaker]
        let engineer = RaceEngineer(settings: .init(), audio: .stub { ports })
        let race = sample(driver)
        #expect(!engineer.shouldAutoStart(race))
        ports = []
        #expect(!engineer.shouldAutoStart(race))
        ports = [.headphones, .builtInSpeaker]
        #expect(!engineer.shouldAutoStart(race))
        ports = [.bluetoothA2DP]
        #expect(engineer.shouldAutoStart(race))
        #expect(!engineer.shouldAutoStart(sample(driver, flag: .finished)))
        #expect(!engineer.shouldAutoStart(sample(driver, flag: .waiting)))
        #expect(!engineer.shouldAutoStart(sample(driver, flag: .stopped)))
        engineer.start(race, automatically: true)
        #expect(!engineer.shouldAutoStart(race))
        ports = [.builtInSpeaker]
        engineer.observe(race)
        #expect(engineer.issue != nil && engineer.entry != nil)
        ports = [.headphones]
        engineer.observe(race)
        #expect(engineer.issue == nil && engineer.entry != nil)
    }

    @MainActor @Test func voiceSampleIsIndependentOfTheRaceHeadphoneRequirement() throws {
        var settings = EngineerSettings()
        settings.language = "en"
        settings.rate = 0.425
        let engineer = RaceEngineer(settings: settings, audio: .stub { [.builtInSpeaker] })
        #expect(engineer.settings.requiresHeadphones)
        let utterance = try #require(engineer.settings.sampleUtterance())
        #expect(utterance.speechString.contains("32 point 8 5"))
        var short = settings
        short.timeFormat = .init(precision: .tenths, rounding: .up)
        #expect(short.sampleUtterance()?.speechString == "Position 3. 32 point 9.")
        #expect(utterance.voice?.language.hasPrefix("en") == true)
        #expect(utterance.rate == Float(settings.rate))
        #expect(!engineer.shouldAutoStart(sample(driver)))
        engineer.start(sample(driver))
        #expect(engineer.issue != nil)
        #expect(engineer.settings.sampleUtterance() != nil)
        #expect(engineer.issue != nil && engineer.settings.requiresHeadphones)
    }

    @MainActor @Test func speakerAndManualModesRespectSettings() {
        var settings = EngineerSettings()
        settings.headphonesOnly = false
        let speaker = RaceEngineer(settings: settings, audio: .stub { [.builtInSpeaker] })
        #expect(speaker.shouldAutoStart(sample(driver)))
        settings.automaticStart = false
        settings.headphonesOnly = true
        let manual = RaceEngineer(settings: settings, audio: .stub { [.builtInSpeaker] })
        #expect(!manual.shouldAutoStart(sample(driver)))
        manual.start(sample(driver))
        #expect(manual.entry != nil && manual.issue == nil)
    }

    @MainActor @Test func detectionAndUpdatesCannotRestartAStoppedEngineer() {
        let engineer = RaceEngineer(settings: .init(), audio: .stub { [.headphones] })
        let entry = sample(driver)
        #expect(engineer.shouldAutoStart(entry))
        engineer.start(entry, automatically: true)
        #expect(engineer.entry?.sameEntry(as: entry) == true)
        engineer.stop()
        engineer.observe(entry)
        #expect(engineer.entry == nil)
        var next = driver
        next.laps = 7
        #expect(!engineer.shouldAutoStart(sample(next)))
        #expect(engineer.shouldAutoStart(sample(next, heat: "next")))
        engineer.start(sample(next))
        #expect(engineer.entry != nil && !engineer.startedAutomatically)
    }

    @MainActor @Test func engineerKeepsAudioActiveBetweenLapsAndHandlesInterruptions() {
        var activations = 0
        var releases = 0
        var ports: [AVAudioSession.Port] = [.headphones]
        let audio = EngineerAudioSession(outputPorts: { ports }, activate: { activations += 1 }, deactivate: { releases += 1 })
        let engineer = RaceEngineer(settings: .init(), audio: audio)
        let race = sample(driver)
        engineer.start(race)
        engineer.observe(race)
        engineer.observe(nil)
        #expect(activations == 1 && releases == 0)
        engineer.handleInterruption(began: true, resume: false)
        engineer.observe(race)
        #expect(activations == 1 && engineer.issue != nil)
        engineer.handleInterruption(began: false, resume: true)
        #expect(activations == 2 && engineer.issue == nil)
        ports = [.builtInSpeaker]
        engineer.observe(race)
        #expect(releases == 1 && engineer.issue != nil)
        ports = [.bluetoothA2DP]
        engineer.observe(race)
        #expect(activations == 3 && engineer.issue == nil)
        engineer.stop()
        #expect(releases == 2)
    }

    private actor InterruptedFeed: LiveTimingSource {
        private(set) var attempts = 0
        private(set) var exits = 0
        private(set) var rejectedFallback = false

        func listen(to track: RaceTrack, onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void) async throws {
            attempts += 1
            defer { exits += 1 }
            if attempts == 2 {
                do {
                    try await onEvent(.connected(.standard))
                } catch URLError.networkConnectionLost {
                    rejectedFallback = true
                }
            }
            try await onEvent(.connected(.activityBox))
            let row = LiveDriver(id: "71", kart: "9", laps: attempts + 5, activityBoxPersonID: "123")
            let race = LiveRace(id: "12", name: "Heat", drivers: [row], flag: .running)
            try await onEvent(.update(receivedAt: .now, race: race))
            try await Task.sleep(for: .seconds(30))
        }
    }

    @MainActor @Test func silentFeedReconnectsAndPreservesTheOriginalSource() async throws {
        let feed = InterruptedFeed()
        let model = LiveTimingModel()
        let engineer = RaceEngineer(settings: .init(), audio: .stub { [.headphones] })
        let race = sample(driver)
        engineer.start(race)
        let watch = Task { await model.watch(scope: race.scope, source: feed, engineer: engineer) }
        defer { watch.cancel() }
        for _ in 0..<100 where model.lastPacketAt == nil { try await Task.sleep(for: .milliseconds(10)) }
        let packet = try #require(model.lastPacketAt)
        model.recoverSilentFeed(now: packet.addingTimeInterval(40))
        #expect(model.connection == .connected)
        model.recoverSilentFeed(now: packet.addingTimeInterval(46))
        #expect(model.connection == .reconnecting)
        for _ in 0..<250 where model.race?.drivers.first?.laps != 7 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await feed.attempts == 2)
        #expect(await feed.rejectedFallback)
        #expect(model.connection == .connected && model.origin == .activityBox)
        #expect(model.race?.drivers.first?.laps == 7)
        watch.cancel()
        await watch.value
        #expect(!model.hasRecentTiming)
        #expect(model.engineerEntries().isEmpty)
    }

    @MainActor @Test func replacingAFeedRetiresTheOldListenerEvenOnTheSameTrack() async throws {
        let model = LiveTimingModel()
        let engineer = RaceEngineer(settings: .init(), audio: .stub { [.headphones] })
        let scope = sample(driver).scope
        let firstFeed = InterruptedFeed()
        let first = Task { await model.watch(scope: scope, source: firstFeed, engineer: engineer) }
        defer { first.cancel() }
        for _ in 0..<100 where model.lastPacketAt == nil { try await Task.sleep(for: .milliseconds(10)) }
        let firstPacket = try #require(model.lastPacketAt)
        let second = Task { await model.watch(scope: scope, source: InterruptedFeed(), engineer: engineer) }
        defer { second.cancel() }
        for _ in 0..<100 where model.lastPacketAt == nil || model.lastPacketAt == firstPacket {
            try await Task.sleep(for: .milliseconds(10))
        }
        let latest = try #require(model.lastPacketAt)
        #expect(latest > firstPacket)
        for _ in 0..<100 {
            if await firstFeed.exits > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await firstFeed.exits == 1)
        await first.value
        #expect(model.lastPacketAt == latest && model.hasRecentTiming)
        second.cancel()
        await second.value
        #expect(!model.hasRecentTiming)
    }

    @Test func partialFramesCannotHideDriverReplacement() {
        let settings = EngineerSettings()
        var events = RaceAnnouncements()
        events.start(sample(driver), settings: settings)
        var partial = driver
        partial.activityBoxPersonID = nil
        _ = events.next(sample(partial), settings: settings)
        #expect(events.entry != nil)
        partial.activityBoxPersonID = "456"
        partial.laps = 7
        #expect(events.next(sample(partial), settings: settings) == nil)
        #expect(events.entry == nil)
    }

    @Test func lateFramesDoNotRewindTheEngineerOrLoseTheFinish() {
        var settings = EngineerSettings()
        settings.language = "en"
        let race = sample(driver)
        var events = RaceAnnouncements()
        events.start(race, settings: settings)
        func frame(_ seconds: TimeInterval, _ phase: LiveRace.Phase) -> PersonalRace {
            var board = race.race
            board.flag = phase
            return PersonalRace(scope: race.scope, driver: race.driver, race: board, origin: race.origin,
                                received: race.received.addingTimeInterval(seconds))
        }
        #expect(events.next(frame(-1, .finished), settings: settings) == nil)
        #expect(events.entry != nil)
        _ = events.next(nil, settings: settings, now: race.received.addingTimeInterval(95))
        let finish = frame(100, .finished)
        #expect(events.next(finish, settings: settings) != nil)
        #expect(events.next(finish, settings: settings) == nil)
        #expect(events.entry == nil)
        events.start(race, settings: settings)
        #expect(events.next(frame(125, .finished), settings: settings) == nil)
    }

    @Test func extendedDisconnectResumesOnSameHeatWithFreshBaseline() {
        let settings = EngineerSettings()
        var events = RaceAnnouncements()
        let race = sample(driver)
        events.start(race, settings: settings)
        _ = events.next(nil, settings: settings, now: race.received.addingTimeInterval(95))
        #expect(events.entry != nil)
        var row = driver
        func later(_ seconds: TimeInterval) -> PersonalRace {
            let sample = self.sample(row)
            return PersonalRace(scope: race.scope, driver: row, race: sample.race, origin: race.origin,
                                received: race.received.addingTimeInterval(seconds))
        }
        row.laps = 9
        row.lastLap = 33_200
        #expect(events.next(later(100), settings: settings) == nil)
        row.laps = 10
        #expect(events.next(later(134), settings: settings) != nil)
    }

    @Test func engineerKeepsShortDisconnectsAndRejectsReusedSlots() {
        let settings = EngineerSettings()
        let race = sample(driver)
        var events = RaceAnnouncements()
        events.start(race, settings: settings)
        #expect(events.next(nil, settings: settings, now: race.received.addingTimeInterval(10)) == nil)
        #expect(events.entry != nil)
        #expect(events.next(nil, settings: settings, now: race.received.addingTimeInterval(31)) == nil)
        #expect(events.entry != nil)
        #expect(events.next(nil, settings: settings, now: race.received.addingTimeInterval(120)) == nil)
        #expect(events.entry == nil)
        var replacement = driver
        replacement.activityBoxPersonID = "456"
        events.start(race, settings: settings)
        #expect(events.next(sample(replacement), settings: settings) == nil)
        #expect(events.entry == nil)
        var restart = driver
        restart.laps = 0
        events.start(race, settings: settings)
        #expect(events.next(sample(restart), settings: settings) == nil)
        #expect(events.entry == nil)
    }

    @Test func engineerOmitsComparisonsAndRecordsByDefault() {
        var settings = EngineerSettings()
        settings.language = "ru"
        var events = RaceAnnouncements()
        var row = driver
        row.lastLap = 32_500
        events.start(sample(row), settings: settings)
        #expect(events.next(sample(row), settings: settings) == nil)
        row.laps = 7
        row.lastLap = 31_990
        row.bestLap = 31_990
        #expect(events.next(sample(row), settings: settings) == "Позиция 2. 31 точка 9 9.")
    }

    @Test func engineerSpeaksOnlyNewLapsAndOneFinish() {
        var settings = EngineerSettings()
        settings.delta = true
        settings.language = "ru"
        var events = RaceAnnouncements()
        var row = driver
        row.lastLap = 32_500
        events.start(sample(row), settings: settings)
        #expect(events.next(sample(row), settings: settings) == nil)
        row.laps = 7
        row.lastLap = 32_040
        let text = events.next(sample(row), settings: settings)
        #expect(text?.contains("32 точка 0 4") == true)
        #expect(text?.contains("Быстрее на") == true)
        #expect(events.next(sample(row), settings: settings) == nil)
        let finish = sample(row, flag: .finished)
        #expect(events.next(finish, settings: settings)?.contains("Финиш") == true)
        #expect(events.entry == nil)
        #expect(events.next(finish, settings: settings) == nil)
        #expect(events.next(sample(row, heat: "other", flag: .finished), settings: settings) == nil)
    }

    @Test func engineerRespectsFrequencyAndPersonalBests() {
        var events = RaceAnnouncements()
        var settings = EngineerSettings()
        settings.records = true
        settings.frequency = 3
        settings.language = "en"
        var row = driver
        events.start(sample(row), settings: settings)
        #expect(events.next(sample(row), settings: settings) == nil)
        row.laps = 7
        row.lastLap = 32_030
        #expect(events.next(sample(row), settings: settings) == nil)
        row.laps = 8
        row.lastLap = 31_990
        row.bestLap = 31_990
        #expect(events.next(sample(row), settings: settings)?.contains("Personal best") == true)
        row.laps = 9
        #expect(events.next(sample(row), settings: settings)?.contains("Position") == true)
        row.laps = 10
        #expect(events.next(sample(row, heat: "13"), settings: settings) == nil)
        #expect(events.next(sample(row, heat: "13", flag: .finished), settings: settings) == nil)
    }

    @Test func backgroundOnlyFinishesTheCurrentLap() {
        let initial = sample(driver)
        #expect(initial.canFinishLap)
        var row = driver
        row.position = 1
        #expect(sample(row).sameEntry(as: initial))
        #expect(!sample(row).completedLap(since: initial))
        row.laps = 7
        #expect(sample(row).completedLap(since: initial))
        #expect(!sample(row, heat: "13").sameEntry(as: initial))
        row.kart = "4"
        #expect(!sample(row).sameEntry(as: initial))
        #expect(!sample(driver, flag: .finished).canFinishLap)
        #expect(!sample(driver, flag: .waiting).canFinishLap)
        #expect(sample(driver, flag: .finished).completedLap(since: initial))
    }

    @Test func backgroundCanUsePassingTimeWithoutALapCounter() {
        var row = driver
        row.laps = nil
        #expect(!sample(row).canFinishLap)
        row.lapStartedAt = .now
        let first = sample(row)
        row.lapStartedAt = row.lapStartedAt?.addingTimeInterval(32)
        #expect(sample(row).completedLap(since: first))
    }

    @Test func personalDisplayIncludesFinishedBoardAndActualKart() {
        let board = LiveRace(id: "1234", name: "Final", drivers: [driver], flag: .finished)
        let race = PersonalRace(scope: .init(track: .revo, api: .activityBox, signedIntoActivityBox: true),
                                driver: driver, race: board, origin: .activityBox, received: .now)
        #expect(race.target.resolve(board, origin: .activityBox)?.kart == "9")
        #expect(race.state.best == "32.005")
        #expect(race.state.finished)
        #expect(race.state.remaining == nil)
        #expect(race.state.position == 2)
        #expect(race.state.laps == 6)
    }

    @Test func requiresAnUnambiguousAccountInsteadOfRowIDOrName() {
        var other = LiveDriver(id: "123", name: "Alex", kart: "5", activityBoxPersonID: "71")
        func find(_ rows: [LiveDriver]) -> LiveDriver? {
            PersonalRace.match(in: LiveRace(name: "Final", drivers: rows), track: .premium, origin: .activityBox,
                               links: .init(), identity: .init(person: "123"))
        }
        #expect(find([other]) == nil)
        #expect(find([other, driver]) == driver)
        other.activityBoxPersonID = "123"
        #expect(find([other, driver]) == nil)
    }

    @Test func ambiguousKartCannotLaunchThePersonalDisplay() {
        let board = LiveRace(name: "Race", drivers: [
            LiveDriver(id: "kart:9:0", kart: "9", activityBoxPersonID: "123"),
            LiveDriver(id: "kart:9:1", kart: "9", activityBoxPersonID: "456")
        ])
        #expect(PersonalRace.match(in: board, track: .premium, origin: .activityBox,
                                   links: .init(), identity: .init(person: "123")) == nil)
    }

    @Test func archiveIDIsScopedToTrackAndFeed() {
        let race = LiveRace(id: "4", name: "Race", drivers: [driver], progress: .remainingLaps(2, total: 8))
        func find(_ track: RaceTrack, _ owner: RaceTrack) -> LiveDriver? {
            PersonalRace.match(in: race, track: track, origin: .standard, links: .init(),
                               identity: .init(archive: .init(track: owner, kind: .driver, id: 71)))
        }
        #expect(find(.revo, .revo) == driver)
        #expect(find(.revo, .premium) == nil)
        #expect(find(.drive, .drive) == nil)
        let personal = PersonalRace(scope: .init(track: .revo, api: .standard, signedIntoActivityBox: false),
                                    driver: driver, race: race, origin: .standard, received: .now)
        #expect(personal.state.remaining == 2)
    }

    @Test func driveNeedsMatchingArchiveResult() {
        let race = LiveRace(id: "kc1", name: "Race", drivers: [driver])
        let archive = LiveRace(id: "4", name: "Race", drivers: [LiveDriver(id: "17", name: "Alex", kart: "9", bestLap: 32005)])
        var links = LiveBoardLinks()
        links.update(primary: race, secondary: archive, track: .drive)
        let identity = PersonalRace.Identity(archive: .init(track: .drive, kind: .driver, id: 17))
        #expect(PersonalRace.match(in: race, track: .drive, origin: .standard, links: links, identity: identity) == driver)
    }

    @Test func primoVerificationDoesNotCarryOverToAnotherHeat() {
        let identity = PersonalRace.Identity(verifiedPrimo: .init(raceID: "first", driverID: "r71"))
        func find(_ id: String) -> LiveDriver? {
            PersonalRace.match(in: LiveRace(id: id, name: "Race", drivers: [driver]), track: .primo,
                               origin: .standard, links: .init(), identity: identity)
        }
        #expect(find("first") == driver)
        #expect(find("second") == nil)
    }
}

#if DEBUG
struct RaceWorkProgressTests {
    private func sample(_ progress: LiveRace.Progress?, after seconds: Int = 0, finished: Bool = false,
                        laps: Int? = nil, crossing: Date? = nil) -> PersonalRace {
        let row = LiveDriver(id: "1", kart: "4", laps: laps, lapStartedAt: crossing)
        let board = LiveRace(id: "123", name: "Heat", drivers: [row], flag: finished ? .finished : .running,
                             progress: progress)
        return PersonalRace(scope: .init(track: .premium, api: .activityBox, signedIntoActivityBox: true),
                            driver: row, race: board, origin: .activityBox, received: Date(timeIntervalSince1970: Double(seconds)))
    }

    @Test func measureOnlyTheRemainingLapsWhenJoiningMidRace() {
        let work = RaceWorkProgress(sample(.remainingLaps(6, total: 15)))
        #expect(work.total == 7)
        #expect(work.completed(sample(.remainingLaps(4, total: 15))) == 2)
        #expect(work.completed(sample(.remainingLaps(8, total: 15))) == 0)
        #expect(work.completed(sample(.remainingLaps(0, total: 15))) == 6)
        #expect(work.completed(sample(nil, finished: true)) == work.total)
    }

    @Test func countdownComesFromTheFeed() {
        let work = RaceWorkProgress(sample(.remainingTime(seconds: 430)))
        #expect(work.completed(sample(.remainingTime(seconds: 430), after: 12)) == 0)
        #expect(work.completed(sample(.remainingTime(seconds: 400), after: 35)) == 30)
        #expect(work.completed(sample(.elapsed(seconds: 45))) == nil)
        #expect(work.completed(sample(.remainingTime(seconds: 0))) == work.total - 1)
        #expect(work.completed(sample(nil, finished: true)) == work.total)
    }

    @Test func untimedRaceWaitsForFinishEvenIfCountdownAppearsLater() {
        for initial in [nil, LiveRace.Progress.elapsed(seconds: 45)] {
            var work = RaceWorkProgress(sample(initial, laps: 6))
            let progress = Progress(totalUnitCount: work.total)
            #expect(work.unit == .untimed)
            work.update(sample(nil, after: 1201, laps: 7), progress: progress)
            #expect(progress.completedUnitCount == 1)
            work.update(sample(.remainingTime(seconds: 0), after: 3600, laps: 7), progress: progress)
            #expect(progress.completedUnitCount == 1)
            work.update(sample(.remainingLaps(1, total: 200), after: 8000, laps: 10), progress: progress)
            #expect(progress.completedUnitCount == 4)
            #expect(progress.isIndeterminate && !progress.isFinished)
            work.update(sample(nil, after: 8100, finished: true, laps: 11), progress: progress)
            #expect(work.crossings == 5 && progress.isFinished)
        }
    }

    @Test func untimedRaceCountsNewCrossingsWithoutLapNumbers() {
        let date = Date.now
        var work = RaceWorkProgress(sample(nil, crossing: date))
        let progress = Progress(totalUnitCount: work.total)
        let next = sample(nil, crossing: date.addingTimeInterval(35))
        work.update(next, progress: progress)
        work.update(next, progress: progress)
        #expect(progress.completedUnitCount == 1 && !progress.isFinished)
    }

    @MainActor @Test func engineerJournalSeparatesPollingGapsFromNetworkErrorsAndIgnoresIdleTime() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let journal = EngineerJournal(defaults: defaults)
        let start = ContinuousClock.now
        journal.monitorTick(now: start)
        journal.monitorTick(now: start + .seconds(3))
        journal.monitorTick(ending: true, now: start + .seconds(18))
        journal.monitorTick(now: start + .seconds(600))
        #expect(journal.report.components(separatedBy: "monitor gap=").count == 2)
        #expect(journal.report.contains("monitor gap=15s"))
        let underlying = NSError(domain: "Transport", code: 10, userInfo: [NSLocalizedDescriptionKey: "private details"])
        journal.disconnected(NSError(domain: NSURLErrorDomain, code: -1200, userInfo: [NSUnderlyingErrorKey: underlying]), retry: 2)
        #expect(journal.report.contains("NSURLErrorDomain code=-1200 cause=Transport/10"))
        #expect(!journal.report.contains("private details"))
    }

    @MainActor @Test func journalSurvivesReopeningAndIsBounded() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let journal = EngineerJournal(defaults: defaults)
        journal.record("old entry")
        for index in 1...200 { journal.record("event \(index)") }
        let date = Date.now
        journal.packet(date)
        let reopened = EngineerJournal(defaults: defaults)
        #expect(!reopened.report.contains("old entry"))
        #expect(reopened.report.contains("event 200"))
        #expect(reopened.report.contains(date.formatted(.iso8601)))
        reopened.clear()
        #expect(!EngineerJournal(defaults: defaults).report.contains("event 200"))
    }
}
#endif
