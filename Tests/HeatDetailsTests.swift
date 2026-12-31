import KartingCore
import UIKit
import Foundation
import Testing
@testable import Karting

struct PresentationTests {
    @Test func lapEvidenceRequiresDistinctConsecutiveTimesAndCompatibleKart() throws {
        func result(_ name: String, _ times: [Int], kart: String? = nil) -> DriverResult {
            var driver = DriverResult(id: 1, position: name == "A" ? "1" : "2", name: name,
                                      kart: kart, laps: times.count, bestLap: "31.100")
            driver.lapResults = times.enumerated().map { LapResult(id: $0.offset, number: $0.offset + 1, time: $0.element) }
            return driver
        }
        let laps = [32110, 31450, 31100, 32888]
        let finish = try #require(PilotRaceMatch.Finish(result("A", laps, kart: "5")))
        let shifted = result("B", [45110] + laps)
        #expect(!finish.matches(shifted))
        #expect(finish.matchesLaps(shifted))
        #expect(!finish.matchesLaps(result("B", laps, kart: "6")))
        #expect(!finish.matchesLaps(result("B", [32110, 31450, 31100, 32889])))
        #expect(!finish.matchesLaps(result("B", [32110, 31450, 0, 31100, 32888])))
        var gap = result("B", laps)
        gap.lapResults[3] = LapResult(id: 3, number: 5, time: laps[3])
        #expect(!finish.matchesLaps(gap))
        let repeated = result("A", Array(repeating: 31100, count: 6))
        #expect(PilotRaceMatch.Finish(repeated)?.matchesLaps(repeated) == false)
    }

    @Test func progressUsesMoscowCalendarAndSkipsEmptyPeriods() throws {
        let sunday = try #require(ArchiveTime.date("04.01.2026 23:59", format: "dd.MM.yyyy HH:mm"))
        let monday = sunday.addingTimeInterval(60)
        let dates = [monday, sunday, monday]
        let weeks = ProgressPeriod.week.intervals(for: dates)
        #expect(weeks.count == 2)
        #expect(ProgressPeriod.day.intervals(for: dates).count == 2)
        #expect(ProgressPeriod.month.intervals(for: dates).count == 1)
        #expect(ProgressPeriod.year.intervals(for: dates).count == 1)
        var filter = ProgressFilter(period: .week)
        #expect(filter.interval(in: weeks)?.start == monday)
        filter.start = weeks.first?.start
        #expect(!filter.includes(monday, in: filter.interval(in: weeks)))
        #expect(filter.includes(sunday, in: filter.interval(in: weeks)))
        #expect(ProgressFilter().includes(nil, in: nil))
        #expect(PrimoCabinet.progressDate("05/01/2026") == monday)
        #expect(PrimoCabinet.progressDate("2026-01-05 00:00:00") == monday)
        #expect(PrimoCabinet.progressDate("2026-01-04T21:00:00Z") == monday)
    }

    @Test
    func raceRowsKeepSourceAndTrackIdentityAndPersonalResults() throws {
        let race = try JSONDecoder().decode(ActivityBoxRaceSummary.self, from: Data("""
        {"id":"42","name":"Финал","date":"2026-12-02T18:17:00+03:00","finishPosition":2,"bestTimeMs":"32000","winner":"Мария"}
        """.utf8))
        let heat = HeatSummary(id: 42, name: "Финал", date: "02.12.2026", time: "18:17", driverCount: 6)
        let personal = RaceListItem.personal(race, on: .premium, matching: ["Андрей"])
        let winner = RaceListItem.personal(race, on: .premium, showsPersonalResult: false)
        let published = RaceListItem.archived(heat, on: .premium)
        var kartChronoHeat = heat
        kartChronoHeat.source = .kartChronoArchive
        let drivePublic = RaceListItem.archived(heat, on: .drive)
        let driveKartChrono = RaceListItem.archived(kartChronoHeat, on: .drive)

        #expect(personal.id != published.id)
        #expect(personal.id != RaceListItem.personal(race, on: .narvskaya).id)
        #expect(personal.id == winner.id)
        #expect(personal.bestLap == "32.000")
        #expect(personal.details.contains(String(localized: "Место \(2)")))
        #expect(personal.details.contains("Андрей"))
        #expect(winner.bestLap == nil)
        #expect(winner.details.count == 1)
        #expect(published.destination.summary.participantCount == 6)
        #expect(drivePublic.id != driveKartChrono.id)
        #expect(drivePublic.destination.resultSource == .publicArchive)
        #expect(driveKartChrono.destination.resultSource == .kartChronoArchive)
    }

    @MainActor
    @Test
    func pilotPresentationPreservesAnExplicitProfileAndDoesNotMatchSameNames() throws {
        let suite = "PilotPresentationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = PilotLibrary(defaults: defaults)
        let reference = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 12))
        let archived = Pilot(reference: reference, name: "Андрей")
        let linked = ActivityBoxFavoritePilot(track: .premium, id: "linked", name: "Андрей")
        #expect(library.link(archived, with: linked))
        library.toggleMe(archived)

        let publicPilot = PilotPresentation.resolve(name: "Андрей", on: .premium, library: library, archive: archived)
        #expect(publicPilot.identity.activityBox?.id == "linked")
        #expect(publicPilot.isMe)
        let explicit = PilotPresentation.resolve(name: "Андрей", on: .premium, library: library, personID: "different", confirmed: linked)
        #expect(explicit.identity.activityBox?.id == "different")
        #expect(!explicit.isMe)
        let unidentified = PilotPresentation.resolve(name: "Андрей", on: .premium, library: library)
        #expect(!unidentified.canOpenProfile)

        let data = Data("""
        [{"position":1,"participant":"Андрей","personId":"other","kart":"17","date":"2026-12-02T18:17:00+03:00","score":"32.100"}]
        """.utf8)
        let rows = try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: data)
        let start = try #require(rows.first?.recordedAt)
        let portraits = ActivityBoxRacePortraits(track: .premium, startedAt: start, records: rows)
        let conflict = PilotPresentation.resolve(name: "Андрей", on: .premium, library: library, archive: archived,
                                                 racePortraits: portraits, kart: "17", bestLap: 32100)
        #expect(conflict.identity.activityBox?.id == "linked")
        let wrongTrack = PilotPresentation.resolve(name: "Андрей", on: .revo, library: library,
                                                   racePortraits: portraits, kart: "17", bestLap: 32100)
        #expect(!wrongTrack.canOpenProfile)
    }
}

struct HeatDetailsTests {
    @Test
    func timingReadsLapsStintsGapsAndPitVisitsFromThePublishedPage() throws {
        let url = URL(string: "https://timing.batyrshin.name/tracks/premium/heats/42")!
        let html = """
        <table id="lap-table"><tr id="lap-4"><td></td></tr><tr id="lap-5"><td></td></tr></table>
        <script type="application/json" class="race-data">
        {"id":42,"name":"Pit\u{53}top · Финал","raceLabel":"Race · 5 laps","startedAt":"3 Dec 2026, 20:42",
         "tags":[{"name":"Pit\u{53}top"},{"name":"Кубок Пит‑\u{421}топ"}],
         "direction":2,"weather":{"temperature":"+3 °C","description":"broken clouds"},
         "hasStints":true,"pitlaneKarts":["101","102"],
         "drivers":[{"id":12,"name":"Иван Иванов","displayName":"Иван","kart":"8","url":"/tracks/premium/drivers/12","kartUrl":"/tracks/premium/karts/8"},
                    {"id":13,"name":"Анна","kart":"5"}],
         "laps":[[null,{"time":"32.386","p":"P2","g":"+1.300","ig":"+0.400","kind":"race","stintNumber":1}],
                 [{"time":"1:17.044","p":"P1","kind":"pit","stintNumber":1,"stintEnd":true},null]],
         "stats":[{"name":"Best","values":["33.010","32.386"],"deltas":["+0.624",null]},
                  {"name":"S1 kart","values":["8","5"]},{"name":"S1 avg","values":["33.223","32.903"]}],
         "pits":[{"lap":5,"time":"00:03:12","driverId":12,"driverName":"Иван","karts":"8 → 101","pitlane":"8 102"}],
         "bestLap":{"lap":4,"driver":1,"time":"32.386"}}
        </script>
        """
        let result = try TimingArchiveParser.parsePage(html, url: url)
        #expect(result.title == "Финал")
        #expect(result.metadata.contains(where: { $0.label == "Серия" && $0.value == "Кубок" }))
        #expect(result.metadata.contains(where: { $0.label == "Направление" && $0.value == "Обратное" }))
        #expect(result.metadata.contains(where: { $0.label == "Погода" && $0.value == "Облачно" }))
        #expect(result.startedAt == ArchiveTime.date("03.12.2026 20:42", format: "dd.MM.yyyy HH:mm"))
        #expect(result.highlights.contains(where: { $0.label == "Лучший круг" && $0.value == "Анна" }))
        #expect(result.pits.first?.driverID == 12)
        #expect(result.pits.first?.change == "8 → 101")

        let first = try #require(result.drivers.first)
        #expect(first.stints.first?.facts.contains(where: { $0.label == "Карт" && $0.value == "8" }) == true)
        #expect(first.lapResults.first?.number == 5)
        #expect(first.lapResults.first?.time == 77044)
        #expect(first.lapResults.first?.isPaceLap == false)
        #expect(first.profile?.url.absoluteString == "https://timing.batyrshin.name/tracks/premium/drivers/12")
        #expect(first.name == "Иван Иванов")
        #expect(first.nickname == "Иван")
        #expect(first.kartProfile?.id == 8)

        let fastest = try #require(result.fastestDriver)
        #expect(fastest.bestLapNumber == 4)
        #expect(fastest.lapResults.first?.position == "2")
        #expect(fastest.lapResults.first?.gap == "+1.300")
        #expect(fastest.lapResults.first?.interval == "+0.400")
    }

    @Test
    func timingJSONFallbackPreservesStartAndSkipsMissingLaps() throws {
        let url = URL(string: "https://timing.batyrshin.name/tracks/narvskaya/heats/42")!
        let json = """
        {"id":42,"name":"Квалификация","started_at":"2026-12-03T20:42:39.987529+03:00",
         "drivers":[{"id":9,"name":"Пилот","position":2,"kart_id":6,"gap":"+0.644",
            "laps":[null,{"number":2,"position":1,"time":37103}],"best_lap":{"number":2,"time":37103}}]}
        """
        let result = try TimingArchiveParser.parseResults(Data(json.utf8), url: url)
        #expect(result.startedAt?.timeIntervalSince1970 != nil)
        let driver = try #require(result.drivers.first)
        #expect(driver.laps == 1)
        #expect(driver.bestLap == "37.103")
        #expect(driver.bestLapNumber == 2)
        #expect(driver.lapResults.first?.position == "1")
        #expect(driver.leaderGap == "+0.644")
        #expect(driver.profile?.id == 9)
        #expect(driver.kartProfile?.id == 6)
    }

    @Test
    func kartChronoDecodesLapSectorsFlagsAndOfficialTotal() throws {
        let url = URL(string: "https://rodeodrive.kartchrono.com/archive/?runId=8")!
        var binary = Data()
        let laps: [(Int32, Int32, Int32)] = [(0, 0, 2), (1, 29912, 32), (2, 31200, 1 << 21), (3, 28000, 18)]
        for (index, time, flags) in laps {
            let values: [Int32] = [-10, index + 10, index, 0, 1, 8000, 9000, 0, time, 900 + index, 400, flags, 0]
            for value in values {
                var word = value.littleEndian
                withUnsafeBytes(of: &word) { binary.append(contentsOf: $0) }
            }
        }
        let html = """
        <script>var jsCompetitors = {"-10":{"num":"9","name":"Пилот","laps":2,"total_time":84444,"theor_lap":29500,
            "binary_laps":"\(binary.base64EncodedString())"}};</script>
        <div id="runStartDate">02.12.2026</div><div id="race_name">Кубок Pit&#32;Stop</div>
        <div id="run_param">1:24</div>
        <div id="dataRow" competitorId=-10><div id="pos">1</div><div id="best_lap_time">29.912</div></div>
        """
        let heat = HeatSummary(id: 8, name: "Финал", date: "02.12.2026", time: "21:36", driverCount: 1)
        let result = try KartChronoParser.parseResults(html, heat: heat, url: url)
        let driver = try #require(result.drivers.first)
        #expect(result.metadata.contains(where: { $0.label == "Серия" && $0.value == "Кубок" }))
        #expect(driver.lapResults.count == 4)
        #expect(driver.lapResults[0].labels == ["Старт"])
        #expect(driver.lapResults[1].sectors == [8000, 9000, nil, nil])
        #expect(driver.lapResults[2].labels == ["Не засчитан"])
        #expect(driver.lapResults[2].isPaceLap == false)
        #expect(!driver.lapResults[2].countsForRace)
        #expect(driver.lapResults[3].labels.contains("После финиша"))
        #expect(!driver.lapResults[3].countsForRace)
        #expect(driver.bestLapNumber == 1)
        #expect(driver.facts.contains(where: { $0.label == "Общее время" && $0.value == "1:24.444" }))
        #expect(driver.facts.contains(where: { $0.label == "Средний круг" && $0.value == "29.912" }))
        #expect(KartChronoParser.decodeLaps("AQID").isEmpty)
    }

    @Test
    func heatChartShowsAllDriversWithoutBridgingMissedLaps() throws {
        var first = DriverResult(id: 12, position: "1", name: "Пилот", kart: "8", laps: 4, bestLap: "30.000")
        first.lapResults = [
            LapResult(id: 0, number: nil, time: nil, position: "2", labels: ["Старт"], isPaceLap: false),
            LapResult(id: 1, number: 1, time: 31_000, position: "1"),
            LapResult(id: 2, number: 2, time: 55_000, position: "3", labels: ["Заезд в боксы"], isPaceLap: false),
            LapResult(id: 3, number: 4, time: 30_000, position: "1"),
            LapResult(id: 4, number: 5, time: 29_000, position: "2", isPaceLap: false, countsForRace: false)
        ]
        var second = DriverResult(id: 30, position: "2", name: "Пилот", kart: "10", laps: 2, bestLap: "31.700")
        second.lapResults = [
            LapResult(id: 1, number: 1, time: 31_700, position: "2"),
            LapResult(id: 2, number: 2, time: 33_100)
        ]
        let charts = HeatChartData(drivers: [first, second])
        #expect(charts.drivers.map(\.id) == [12, 30])
        #expect(charts.hasMarkedLaps(for: .lapTime))

        let driver = try #require(charts.drivers.first)
        #expect(driver.positions.map { $0.points.map(\.lap) } == [[0, 1, 2], [4]])
        #expect(driver.positions.flatMap(\.points).map(\.value) == [2, 1, 3, 1])
        #expect(driver.cleanTimes.map { $0.points.map(\.lap) } == [[1], [4]])
        #expect(driver.allTimes.map { $0.points.map(\.lap) } == [[1, 2], [4]])
        #expect(driver.best(for: .lapTime, includeMarkedLaps: false) == 30_000)
        #expect(charts.drivers.last?.positions.flatMap(\.points).map(\.lap) == [1])
        #expect(HeatChartMetric.position.yValue(1) > HeatChartMetric.position.yValue(2))
    }

    @Test
    func heatChartComparesOnlyRecordedSectorsForEachDriver() throws {
        var first = DriverResult(id: 1, position: nil, name: "Пилот", kart: "8", laps: 3, bestLap: nil)
        first.lapResults = [
            .init(id: 1, number: 1, time: nil, sectors: [8_120, nil, nil]),
            .init(id: 2, number: 2, time: nil, sectors: [7_800, 9_700], isPaceLap: false),
            .init(id: 3, number: 3, time: nil, sectors: [nil, 9_800, 0]),
            .init(id: 4, number: 4, time: nil, sectors: [7_200, nil, 1_000], countsForRace: false)
        ]
        var second = DriverResult(id: 2, position: nil, name: "Пилот", kart: "10", laps: 1, bestLap: nil)
        second.lapResults = [.init(id: 1, number: 1, time: nil, sectors: [8_900, nil, 9_900])]
        let charts = HeatChartData(drivers: [first, second])
        let driver = try #require(charts.drivers.first)
        #expect(HeatChartData.canChart(first))
        #expect(charts.metrics == [.sector(1), .sector(2), .sector(3)])
        #expect(charts.hasMarkedLaps(for: .sector(2)))
        #expect(driver.segments(for: .sector(2), includeMarkedLaps: false).flatMap(\.points).map(\.lap) == [3])
        #expect(driver.best(for: .sector(1), includeMarkedLaps: false) == 8_120)
        #expect(driver.best(for: .sector(1), includeMarkedLaps: true) == 7_800)
        #expect(driver.best(for: .sector(3), includeMarkedLaps: true) == nil)
    }

    @Test
    func primoFinalClassificationComparesPublishedSectorsWithoutInventingLapNumbers() {
        var first = DriverResult(id: 1, position: "1", name: "One", kart: "8", laps: 19, bestLap: "28.020")
        first.facts = [.init(label: "S1", value: "14.218"), .init(label: "S2", value: "13.900")]
        var second = DriverResult(id: 2, position: "2", name: "Two", kart: "10", laps: 19, bestLap: "28.052")
        second.facts = [.init(label: "S1", value: "14.086"), .init(label: "S2", value: "—")]
        first.facts += [.init(label: "S3", value: "0.000"), .init(label: "S4", value: "7.700"),
                        .init(label: "S5", value: "6.201"), .init(label: "S6", value: "6.100")]
        second.facts += [.init(label: "S3", value: "8.000"), .init(label: "S4", value: "7.710"),
                         .init(label: "S5", value: "6.105"), .init(label: "S6", value: "6.200")]
        let comparison = HeatChartData.publishedSectorComparison([first, second])
        #expect(comparison.map(\.id) == [1, 4, 5])
        #expect(comparison.last?.readings.map(\.time) == [6_105, 6_201])
        #expect(comparison.first?.readings.map(\.id) == [2, 1])
        #expect(comparison.first?.readings.map(\.time) == [14_086, 14_218])
        #expect(HeatChartData(drivers: [first, second]).metrics.isEmpty)
    }

    @Test
    func primoArchiveFeedsFourthAndFifthSectorsIntoComparison() throws {
        let html = """
        <h1>Race</h1><p class="session-sub">Track — <time datetime="2026-01-03T08:30:00.000Z"></time></p>
        <h2>Final classification</h2><div><table>
        <tr><th>Driver</th><th>Kart</th><th>S4</th><th>S5</th></tr>
        <tr><td>A</td><td>12</td><td>6.200</td><td>5.710</td></tr>
        <tr><td>B</td><td>13</td><td>6.100</td><td>5.800</td></tr></table></div>
        """
        let results = try PrimoArchiveParser.results(html, id: 18, replay: nil)
        let comparison = HeatChartData.publishedSectorComparison(results.drivers)
        #expect(comparison.map(\.id) == [4, 5])
        #expect(comparison.map { $0.readings.first?.time } == [6100, 5710])
        #expect(HeatChartData(drivers: results.drivers).metrics.isEmpty)
    }

    private struct PrimoArchiveTransport: HTTPTransport {
        func data(for request: URLRequest, retry: Bool) async throws -> Data {
            let header = #"<p class="session-sub">Track — <time datetime="2026-01-03T08:30:00.000Z"></time></p>"#
            let table = """
            <div><table><tr><th>Pos.</th><th>Driver</th><th>Kart</th><th>Best lap</th><th>S1</th></tr>
            <tr><td>1</td><td></td><td>12</td><td>28.016</td><td>9.101</td></tr>
            <tr><td>2</td><td>Blue</td><td>7</td><td>29.005</td><td>9.122</td></tr></table></div>
            """
            switch request.url {
            case PrimoArchiveParser.url:
                return Data((#"<h3><a href="/en/results/primo-karting/18">Race</a></h3>"# + header + table).utf8)
            case PrimoArchiveParser.url.appending(path: "18"):
                return Data(("<h1>Race</h1>" + header + "<h2>Final classification</h2>" + table).utf8)
            case PrimoArchiveParser.replayURL(18):
                return Data(#"{"frames":[{"rows":[{"kart_no":"12","driver":null,"laps":2,"last_lap":"28.016","s1":"9.101"}]}]}"#.utf8)
            default:
                throw URLError(.unsupportedURL)
            }
        }
    }

    @Test
    func primoKartLabelIsConfinedToPresentation() async throws {
        let transport = PrimoArchiveTransport()
        let archive = RaceArchiveRepository(http: transport)
        let page = try await archive.history(track: .primo, before: nil)
        let heat = try #require(page.days.first?.heats.first)
        #expect(heat.driverCount == 2)
        let results = try await archive.results(track: .primo, heat: heat)
        let kart = try #require(results.fastestDriver)
        let number = "12"
        let label = String(localized: "Карт №\(number)")
        #expect(kart.resultLabel == label && kart.secondaryKart == nil)
        #expect(kart.kartProfile?.id == 12 && kart.bestLapNumber == 2)
        #expect(kart.profile == nil && PilotRaceMatch.Finish(kart) == nil)
        let chart = try #require(HeatChartData(drivers: results.drivers).drivers.first)
        #expect(chart.name == label && chart.kart == nil)
        let sectors = try #require(HeatChartData.publishedSectorComparison(results.drivers).first)
        #expect(sectors.readings.map(\.name) == [label, "Blue"])
        #expect(sectors.readings.map(\.kart) == [nil, "7"])
        let records = try await PrimoRecords(http: transport).results()
        #expect(records.recentRosters.flatMap(\.names) == ["Blue"])
    }

    @Test
    func primoMobileHistoryKeepsResultAndMemberIDsSeparateForNamesakes() {
        let html = """
        <div class="row" data-member="101" data-result="201" onclick="show_2_member_session(this)">
            <div class="rank" data-rank="1">1</div>
            <div class="photo"><div></div></div><div class="name">А &amp; Б</div><div class="time">28.066</div>
        </div>
        <div class="row" data-member="0" data-result="202"><div class="rank">2</div><div class="name">А &amp; Б</div></div>
        <div class="row" data-member="103" data-result="0"><div class="rank">3</div><div class="name">В</div></div>
        """
        let roster = PrimoCabinet.parsePersonalLapDrivers(html)
        #expect(roster.map(\.name) == ["А & Б", "А & Б", "В"])
        #expect(roster.map(\.resultID) == ["201", "202", nil])
        #expect(roster.map(\.memberID) == ["101", nil, "103"])
        #expect(roster.map(\.canLoadLaps) == [true, true, true])
        #expect(roster.first?.bestLap == "28.066")
    }

    @Test
    func primoMobileHistoryPreservesMissingLapsAndUpToFiveSectors() throws {
        let laps = try PrimoCabinet.parsePersonalLaps("""
        [
            {"lap":4,"time_millisecond":29150,"sector_1_millisecond":0,"sector_4_millisecond":8000,"sector_5_millisecond":7000},
            {"lap":2,"time_millisecond":28066,"sector_1_millisecond":14000,"sector_2_millisecond":14066},
            {"lap":2,"time_millisecond":0,"sector_1_millisecond":14000},
            {"lap":3,"time_millisecond":0,"sector_1_millisecond":0}
        ]
        """)
        #expect(laps.map(\.id) == [2, 4])
        #expect(laps.first?.time == 28_066)
        #expect(laps.first?.sectors == [14_000, 14_066, nil, nil, nil])
        #expect(laps.last?.sectors == [nil, nil, nil, 8_000, 7_000])
        #expect(try PrimoCabinet.parsePersonalLaps("[]").isEmpty)
    }

    @Test
    func kartTrendsRequireOptInAndPreserveRanking() throws {
        let now = try #require(ArchiveTime.date("2026-12-27", format: "yyyy-MM-dd"))
        var archive: [KartRanking] = []
        for kart in 1...4 {
            let ref = try #require(TimingProfileReference(track: .premium, kind: .kart, id: kart))
            var rows: [TimingProfileResult] = []
            for day in [6, 5, 3, 2] {
                for pilot in 0..<6 {
                    let slot = pilot + kart
                    let driver = TimingProfileReference(track: .premium, kind: .driver, id: pilot + 1)
                    let heat = HeatSummary(id: day * 10 + slot, name: "Heat", date: "", time: "", driverCount: 4)
                    let date = now.addingTimeInterval(Double(slot * 1200 - day * 86400))
                    let ms = kart == 1 && day <= 3 ? 29700 : 30000
                    rows.append(TimingProfileResult(id: heat.id, heat: heat, lapTime: ms, date: date,
                                                    when: "", counterpart: driver, counterpartName: nil))
                }
            }
            archive.append(KartRanking(id: ref, bestLap: kart == 1 ? 29700 : 30000, sample: KartLapSample(results: rows)))
        }
        let scope = TimingRankingScope(track: .premium, period: .week)
        let normal = KartRankingMerge.entries(archive: archive, finishes: [], observed: [], published: [], for: scope, now: now)
        let enabled = KartRankingMerge.entries(archive: archive, finishes: [], observed: [], published: [],
                                               for: scope, now: now, includeTrends: true)
        #expect(normal.allSatisfy { $0.trend == nil })
        let first = try #require(enabled.first { $0.id == "1" })
        let trend = try #require(first.trend)
        #expect(trend.change?.percent == -1 && trend.change?.agreeing == 3)
        #expect(trend.peers.map(\.heats) == [20, 16, 12])
        #expect(normal.first { $0.id == "1" }?.adjustments[.balanced]?.percent == first.adjustments[.balanced]?.percent)
    }

    @Test
    func kartInsightsAreOptionalAndUseOnlyIdentifiedHeatsInTheSelectedPeriod() throws {
        let now = try #require(ArchiveTime.date("2026-12-27", format: "yyyy-MM-dd"))
        var archive = [KartRanking]()
        for kart in 1...3 {
            let ref = try #require(TimingProfileReference(track: .premium, kind: .kart, id: kart))
            var rows = [TimingProfileResult]()
            for index in 0...5 {
                let offset = [900_000, 180_000, 90_000, 3_600, 2_400, 1_200][index]
                let pilot = index == 2 ? nil : TimingProfileReference(track: .premium, kind: .driver, id: (kart + index) % 3 + 1)
                let heat = HeatSummary(id: index + 10, name: "Heat", date: "", time: "", driverCount: 3)
                let ms = index == 0 || index == 2 ? 10_000 : 30_000 + 100 * kart + index
                rows.append(TimingProfileResult(id: heat.id, heat: heat, lapTime: ms,
                                                date: now.addingTimeInterval(-Double(offset)), when: "",
                                                counterpart: pilot, counterpartName: nil))
            }
            archive.append(KartRanking(id: ref, bestLap: 10_000, sample: KartLapSample(results: rows)))
        }
        let scope = TimingRankingScope(track: .premium, period: .week)
        let off = KartRankingMerge.entries(archive: archive, finishes: [], observed: [], published: [], for: scope, now: now)
        let on = KartRankingMerge.entries(archive: archive, finishes: [], observed: [], published: [], for: scope,
                                          now: now, includeInsights: true)
        #expect(off.allSatisfy { $0.insights.isEmpty })
        let kart = try #require(on.first { $0.id == "1" })
        let original = try #require(off.first { $0.id == kart.id })
        let insight = try #require(kart.insights.first)
        #expect(kart.bestLap == 10_000 && kart.averageLap == original.averageLap)
        #expect(kart.adjustments[.balanced]?.percent == original.adjustments[.balanced]?.percent)
        #expect(kart.trend == nil && insight.benchmark.drivers == 3)
        #expect(insight.benchmark.threeDriverMS == 30_105)
        #expect(insight.benchmark.dailyBests.map(\.timeMS) == [30_101, 30_103])
        #expect(insight.rotations.first?.entries.first?.kart == "1")
        #expect(insight.swaps.isEmpty)

        let rows = try #require(archive.first?.sample?.driverResults)
        let profile = TimingProfile(name: "Kart", lapCount: nil, heatCount: nil, results: rows)
        let dayOnly = try #require(KartRankingMerge.profileInsights(profile, for: archive[0].id, period: .day, now: now).first)
        #expect(dayOnly.benchmark.dailyBests.map(\.timeMS) == [30_103])
        #expect(dayOnly.benchmark.threeDriverMS == 30_105)
        #expect(dayOnly.swaps.isEmpty && dayOnly.rotations.isEmpty)
    }

    @Test
    func rankingRetainsAllScoringMethodsAndSkipsUnsupportedKarts() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func kart(_ number: Int, driver: Int, ms: Int) throws -> KartRanking {
            let ref = try #require(TimingProfileReference(track: .premium, kind: .kart, id: number))
            let pilot = TimingProfileReference(track: .premium, kind: .driver, id: driver)
            let heat = HeatSummary(id: number, name: "Heat", date: "", time: "", driverCount: 1)
            let row = TimingProfileResult(id: 1, heat: heat, lapTime: ms, date: now, when: "", counterpart: pilot, counterpartName: nil)
            return KartRanking(id: ref, bestLap: ms, sample: KartLapSample(results: [row]))
        }
        let archive = try [kart(1, driver: 3, ms: 30000), kart(2, driver: 3, ms: 29000), kart(3, driver: 4, ms: 25000)]
        let entries = KartRankingMerge.entries(archive: archive, finishes: [], observed: [], published: [],
                                                for: .init(track: .premium, period: .fortnight), now: now)
        let first = try #require(entries.first { $0.id == "1" })
        #expect(first.averageLap == 30000 && first.heatCount == 1)
        let match = try #require(first.matches.first)
        #expect(match.opponent == "2" && match.losses == 1 && match.gapMS == 1000)
        #expect(match.earlier == nil && match.later == nil)
        #expect(entries.first { $0.id == "3" }?.matches.isEmpty == true)
        #expect(first.adjustments[.classic]?.percent == 1.7)
        #expect(first.adjustments[.balanced]?.percent == 1.0)
        #expect(first.adjustments[.recent]?.percent == 1.0)
        #expect(first.adjustments[.balanced]?.drivers == 1)
        #expect(entries.first { $0.id == "3" }?.adjustments.isEmpty == true)
    }

    @Test
    func kartPaceComparesTheSameDriverAndSeparatesUnconnectedFleets() throws {
        let day = Date(timeIntervalSince1970: 1_796_325_239)
        func sample(_ kart: String, _ driver: String, _ ms: Int, heat: String = "1",
                    date: Date? = nil, configuration: String = "A") -> KartPaceAdjustment.Sample {
            .init(kart: kart, driver: .activityBox(driver), source: .activityBoxSaved,
                  date: date ?? day, configuration: configuration, heatID: heat, time: ms)
        }
        let scores = KartPaceAdjustment.scores(samples: [
            sample("1", "fast", 30_000), sample("1", "fast", 35_000),
            sample("2", "fast", 29_000, heat: "2"), sample("1", "slow", 40_000),
            sample("2", "slow", 38_667, heat: "2"), sample("3", "only-on-3", 25_000),
            sample("4", "other", 31_000), sample("5", "other", 30_000, heat: "2"),
            sample("6", "fast", 25_000, configuration: "B"),
            sample("7", "fast", 25_000, date: day.addingTimeInterval(86_400))
        ])
        let a = try #require(scores["1"])
        let b = try #require(scores["2"])
        #expect(a.group == b.group)
        #expect(a.percent == 1.7)
        #expect(b.percent == -1.7)
        #expect(b.comparisons == 2)
        #expect(a.sources == [.activityBoxSaved])
        #expect(scores["4"]?.group == scores["5"]?.group)
        #expect(scores["4"]?.group != a.group)
        #expect(scores["3"] == nil)
        #expect(scores["6"] == nil)
        #expect(scores["7"] == nil)
    }

    @Test
    func driverProfileReadsSummaryAndLinksAcrossNewYear() throws {
        let reference = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 12))
        let now = try #require(ArchiveTime.date("02.01.2027 20:00", format: "dd.MM.yyyy HH:mm"))
        let html = """
        <h2>Пилот &amp; Ко <a href="/tracks/premium/drivers/12/compare"></a></h2>
        <h5>Stat for 3 months</h5><b>Laps:</b> 789<br><b>Heats:</b> 46
        <table><tbody>
        <tr><td><a href="/tracks/premium/heats/42">Финал</a></td><td><a href="/tracks/premium/karts/8">8</a></td>
            <td>31.709</td><td>Jan 02, 19:23</td></tr>
        <tr><td><a href="/tracks/premium/heats/41">Квалификация</a></td><td>5</td><td>32.068</td><td>Dec 30, 20:02</td></tr>
        <tr><td><a href="/tracks/narvskaya/heats/99">Другая трасса</a></td><td>5</td><td>30.001</td><td>Dec 29, 21:00</td></tr>
        </tbody></table>
        """
        let profile = try TimingProfileParser.parse(html, reference: reference, now: now)
        #expect(profile.name == "Пилот & Ко")
        #expect(profile.lapCount == 789)
        #expect(profile.heatCount == 46)
        #expect(profile.bestLap == 31709)
        #expect(profile.results.map(\.heat.id) == [42, 41])
        #expect(profile.results.first?.counterpart?.id == 8)
        #expect(profile.results.last?.date == ArchiveTime.date("30.12.2026 20:02", format: "dd.MM.yyyy HH:mm"))
    }

    @Test
    func kartProfileUsesSelectedPeriodAndReadsTimes() throws {
        let reference = try #require(TimingProfileReference(track: .narvskaya, kind: .kart, id: 8))
        let url = TimingProfileParser.url(for: reference, period: .fortnight)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "p", value: "14d")) == true)
        let html = """
        <h4>Kart <span>8</span></h4>
        <table><tbody><tr><td>1:13.413</td><td><a href="/tracks/narvskaya/drivers/12">Пилот</a></td>
        <td><a href="/tracks/narvskaya/heats/42">Финал</a></td><td>Dec 03, 20:10</td></tr></tbody></table>
        """
        let profile = try TimingProfileParser.parse(html, reference: reference)
        #expect(profile.name == "Карт №8")
        #expect(profile.bestLap == 73413)
        #expect(profile.results.first?.counterpartName == "Пилот")
        #expect(profile.results.first?.counterpart?.kind == .driver)
        #expect(profile.results.first?.heat.id == 42)
        #expect(try TimingProfileParser.parse("<h4>Kart <span>8</span></h4>", reference: reference).results.isEmpty)
    }

    @Test
    func pilotRankingKeepsBestTimesAndTrackScopedProfiles() throws {
        let scope = TimingRankingScope(track: .narvskaya, period: .week)
        let url = TimingProfileParser.rankingURL(for: scope, kind: .driver)
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "p", value: "7d")) == true)
        let html = """
        <table><tbody>
        <tr><td>1</td><td><a href="/tracks/narvskaya/drivers/12">Пилот &amp; Ко</a></td><td>8</td><td>1:12.705</td><td>Финал</td><td>Dec 03</td></tr>
        <tr><td>2</td><td><a href="/tracks/narvskaya/drivers/12">Пилот &amp; Ко</a></td><td>5</td><td>1:13.223</td><td>Практика</td><td>Dec 03</td></tr>
        <tr><td>3</td><td><a href="/tracks/premium/drivers/12">Другой профиль</a></td><td>8</td><td>1:15.035</td><td>Финал</td><td>Dec 03</td></tr>
        </tbody></table>
        """
        let ranking = try TimingProfileParser.parsePilotRankings(html, url: url)
        let first = try #require(ranking.first)
        #expect(ranking.count == 1)
        #expect(first.id.track == .narvskaya)
        #expect(first.pilot.displayName == "Пилот & Ко")
        #expect(first.bestLap == 72705)
    }

    @Test
    func recentPilotSearchKeepsSeparateIDsForTheSameName() {
        let url = TimingArchiveParser.archiveURL(for: .premium)
        let html = """
        <a href="/tracks/premium/drivers/12">Андрей</a>
        <a href="/tracks/premium/drivers/24"><b>Андрей</b></a>
        <a href="/tracks/premium/drivers/31">Андрей Петров</a>
        <a href="/tracks/premium/drivers/12">Андрей</a>
        <a href="/tracks/narvskaya/drivers/12">Андрей</a>
        """
        let pilots = TimingProfileParser.parseRecentPilots(html, url: url)
        #expect(pilots.map(\.reference.id) == [12, 24, 31])
        #expect(pilots.map(\.displayName) == ["Андрей", "Андрей", "Андрей Петров"])
    }

    @Test
    func archiveIndexFindsNamesakesAndHistoricNamesByProtocolID() throws {
        let archive = TimingArchiveParser.archiveURL(for: .premium)
        let latest = Data("""
        {"id":42,"drivers":[{"id":12,"name":"Андрей Петров","display_name":"Петрович","laps":{"unavailable":true}},
          {"id":24,"name":"Андрей Петров"},{"id":0,"name":"Без имени"},{"name":"Пилот без ID"}]}
        """.utf8)
        let older = Data(#"{"id":41,"drivers":[{"id":12,"name":"Другой ник"}]}"#.utf8)
        var index = ArchivePilotIndex()
        index.record(try TimingArchiveParser.parseProtocolPilots(latest, url: archive.appending(path: "42")),
                     in: HeatSummary(id: 42, name: "Финал", date: "03.12.2026", time: "21:45", driverCount: nil))
        index.record(try TimingArchiveParser.parseProtocolPilots(older, url: archive.appending(path: "41")),
                     in: HeatSummary(id: 41, name: "Практика", date: "29.11.2026", time: "20:30", driverCount: nil))
        index.nextCursor = 101
        index.hasScannedLatest = true
        let restored = try JSONDecoder().decode(ArchivePilotIndex.self, from: JSONEncoder().encode(index))
        #expect(restored.matches("АНДРЕЙ").map(\.id.id) == [12, 24])
        #expect(restored.matches("Петрович").map(\.id.id) == [12])
        #expect(restored.matches("другой ник").first?.pilot.displayName == "Андрей Петров")
        #expect(restored.matches("24").map(\.id.id) == [24])
        #expect(restored.matches("Без имени").isEmpty)
        #expect(restored.matches("Пилот без ID").isEmpty)
        #expect(restored.indexedHeatIDs == [41, 42])
        #expect(restored.nextCursor == 101)
        #expect(restored.hasScannedLatest)
        #expect(throws: ArchiveError.self) {
            try TimingArchiveParser.parseProtocolPilots(latest, url: archive.appending(path: "41"))
        }
    }

    @Test
    func listedPilotIsSearchableWhileProtocolDetailsAreUnavailable() throws {
        let url = TimingArchiveParser.archiveURL(for: .premium).appending(path: "42")
        let reference = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 158))
        var index = ArchivePilotIndex()
        index.seed([Pilot(reference: reference, name: "Андрей")])
        #expect(index.matches("158").first?.id == reference)
        #expect(index.indexedHeatIDs.isEmpty)

        let html = """
        <script type="application/json" class="race-data">
        {"id":42,"drivers":[{"id":158,"name":"Андрей","displayName":"Ник"}]}
        </script>
        """
        let roster = try TimingArchiveParser.parseProtocolPilots(TimingArchiveParser.racePageData(html), url: url)
        let heat = HeatSummary(id: 42, name: "Заезд", date: "03.12.2026", time: "21:45", driverCount: nil)
        index.record(roster, in: heat)
        #expect(index.matches("Ник").first?.id == reference)
        #expect(index.matches("Андрей").count == 1)
        #expect(index.indexedHeatIDs == [42])
    }

    @MainActor
    @Test
    func selectingOnePilotDoesNotMatchTheirNamesakes() throws {
        let suite = "PilotIdentityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 12))
        let second = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 24))
        let otherTrack = try #require(TimingProfileReference(track: .narvskaya, kind: .driver, id: 12))
        let library = PilotLibrary(defaults: defaults)
        library.toggleMe(Pilot(reference: first, name: "Андрей"))
        #expect(library.isMe(first))
        #expect(!library.isMe(second))
        #expect(!library.isMe(otherTrack))

        let reopened = PilotLibrary(defaults: defaults)
        #expect(reopened.myProfile(on: .premium)?.reference == first)
        reopened.toggleMe(Pilot(reference: second, name: "Андрей"))
        #expect(reopened.myProfile(on: .premium)?.reference == second)
        #expect(!reopened.isMe(first))
    }

    @Test
    func kartRankingUsesOfficialBestAndAveragesOneBestLapPerHeat() throws {
        let scope = TimingRankingScope(track: .premium, period: .day)
        let rankingURL = TimingProfileParser.rankingURL(for: scope, kind: .kart)
        let index = """
        <table><tbody><tr><td><a href="/tracks/premium/karts/7?p=1d">7</a></td><td>31.079</td>
        <td>Пилот</td><td>Финал</td><td>Dec 03, 20:10</td></tr></tbody></table>
        """
        let ranked = try TimingProfileParser.parseKartRankings(index, url: rankingURL)
        let kart = try #require(ranked.first)
        #expect(kart.id.id == 7)
        #expect(kart.id.track == .premium)
        #expect(kart.bestLap == 31079)
        #expect(kart.sample == nil)

        let details = """
        <h4>Kart <span>7</span></h4>
        <table><tbody>
        <tr><td>31.079</td><td>Пилот А</td><td><a href="/tracks/premium/heats/42">Финал</a></td><td>Dec 03, 20:10</td></tr>
        <tr><td>1:21.000</td><td>Пилот Б</td><td><a href="/tracks/premium/heats/42">Финал</a></td><td>Dec 03, 20:10</td></tr>
        <tr><td>32.500</td><td>Пилот В</td><td><a href="/tracks/premium/heats/41">Квалификация</a></td><td>Dec 03, 19:45</td></tr>
        </tbody></table>
        """
        let profile = try TimingProfileParser.parse(details, reference: kart.id)
        let sample = KartLapSample(results: profile.results)
        #expect(sample.heatCount == 2)
        #expect(sample.averageLap == 31790)
        #expect(KartLapSample(results: []).averageLap == nil)
    }

    @MainActor
    @Test
    func pilotLibraryMigratesAndKeepsFavoritesIndependentFromMyProfiles() throws {
        let suite = "PilotLibraryTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(12, forKey: "favoriteTimingDriver.premium")
        let premium = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 12))
        let narvskaya = try #require(TimingProfileReference(track: .narvskaya, kind: .driver, id: 12))
        let otherPremium = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 34))
        let library = PilotLibrary(defaults: defaults)
        #expect(library.isFavorite(premium))
        #expect(!library.isFavorite(narvskaya))
        #expect(library.myProfile(on: .premium) == nil)
        #expect(library.myProfile(on: .narvskaya) == nil)

        library.updateName("Пилот", for: premium)
        library.toggleFavorite(Pilot(reference: narvskaya, name: "Пилот Нарвской"))
        library.toggleMe(Pilot(reference: premium, name: "Пилот"))
        library.toggleMe(Pilot(reference: narvskaya, name: "Пилот Нарвской"))
        library.toggleMe(Pilot(reference: otherPremium, name: "Свой профиль"))
        #expect(library.favorites.count == 2)
        #expect(library.favorites.first?.name == "Пилот")
        #expect(!library.isMe(premium))
        #expect(library.isMe(otherPremium))
        #expect(library.isMe(narvskaya))

        let reopened = PilotLibrary(defaults: defaults)
        let activityBoxPremium = ActivityBoxFavoritePilot(track: .premium, id: "12", name: "Пилот Activity Box")
        let activityBoxNarvskaya = ActivityBoxFavoritePilot(track: .narvskaya, id: "12", name: "Пилот Нарвской Activity Box")
        #expect(!reopened.isFavorite(activityBoxPremium))
        reopened.toggleFavorite(activityBoxPremium)
        reopened.toggleFavorite(activityBoxNarvskaya)
        reopened.toggleFavorite(activityBoxPremium)
        reopened.toggleFavorite(Pilot(reference: premium, name: "Пилот"))
        reopened.toggleMe(Pilot(reference: otherPremium, name: "Свой профиль"))
        let final = PilotLibrary(defaults: defaults)
        #expect(final.favorites.map(\.reference) == [narvskaya])
        #expect(!final.isFavorite(activityBoxPremium))
        #expect(final.isFavorite(activityBoxNarvskaya))
        #expect(final.myProfile(on: .premium) == nil)
        #expect(final.myProfile(on: .narvskaya)?.reference == narvskaya)
    }
    @MainActor
    @Test
    func linkedProfilesShareOneFavoriteAndTheSignedInIdentityWins() throws {
        let suite = "PilotLinkTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reference = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 158))
        let namesake = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 159))
        let pilot = Pilot(reference: reference, name: "Андрей")
        let otherPilot = Pilot(reference: namesake, name: "Андрей")
        let box = ActivityBoxFavoritePilot(track: .premium, id: "200", name: "Андрей")
        let otherBox = ActivityBoxFavoritePilot(track: .premium, id: "201", name: "Андрей")
        let library = PilotLibrary(defaults: defaults)
        library.toggleFavorite(pilot)
        library.toggleFavorite(box)
        library.toggleFavorite(otherBox)
        library.toggleMe(otherPilot)
        #expect(library.unifiedFavorites(on: .premium).count == 3)
        #expect(library.link(pilot, with: box))
        #expect(!library.link(otherPilot, with: box))
        #expect(!library.link(pilot, with: otherBox))
        #expect(!library.link(pilot, with: .init(track: .narvskaya, id: box.id, name: box.name)))

        let account = try JSONDecoder().decode(ActivityBoxProfile.self, from: Data(#"{"personId":"200","name":"Андрей"}"#.utf8))
        library.setActivityBoxAccount(account, on: .premium)
        library.toggleMe(otherPilot)
        #expect(library.isMe(reference))
        #expect(library.isMe(box))
        #expect(!library.isMe(otherBox))
        #expect(!library.isMe(namesake))
        #expect(library.legacyProfile(on: .premium)?.reference == namesake)
        let reopened = PilotLibrary(defaults: defaults)
        reopened.setActivityBoxSession(true, on: .premium)
        #expect(reopened.isMe(reference))
        #expect(reopened.unifiedFavorites(on: .premium).count == 2)
        reopened.toggleFavorite(box)
        #expect(!reopened.isFavorite(reference))
        #expect(reopened.isFavorite(otherBox))
        reopened.toggleFavorite(pilot)
        #expect(reopened.isFavorite(box))
        reopened.unlink(box)
        #expect(!reopened.isMe(reference))
        #expect(reopened.isFavorite(reference))
        #expect(!reopened.isFavorite(box))
        #expect(!PilotLibrary(defaults: defaults).allowsAutoLink(box))
    }

    @Test
    func existingPersonalArchiveLinkRequiresTwoUnambiguousSharedResults() throws {
        let races = try ActivityBoxRaceSummary.decodeList(Data("""
        [{"id":"a","date":"2026-12-01T22:32:45","bestTimeMs":"32000"},
         {"id":"b","date":"2026-12-02T18:17:23","bestTimeMs":"33000"}]
        """.utf8))
        func result(id: Int, date: String, time: Int) -> TimingProfileResult {
            let heat = HeatSummary(id: id, name: "Заезд", date: "", time: "", driverCount: nil)
            return TimingProfileResult(id: id, heat: heat, lapTime: time, date: ActivityBoxDate.parse(date),
                                       when: "", counterpart: nil, counterpartName: nil)
        }
        let first = result(id: 1, date: "2026-12-01T22:32:00", time: 32000)
        let second = result(id: 2, date: "2026-12-02T18:17:00", time: 33000)
        let ambiguous = result(id: 3, date: "2026-12-02T18:17:01", time: 33000)
        let wrongTime = result(id: 2, date: "2026-12-02T18:17:00", time: 33001)
        #expect(PilotRaceMatch.confirmsIdentity(personal: races, archive: [first, second]))
        #expect(!PilotRaceMatch.confirmsIdentity(personal: races, archive: [first, first]))
        #expect(!PilotRaceMatch.confirmsIdentity(personal: races, archive: [first, second, ambiguous]))
        #expect(!PilotRaceMatch.confirmsIdentity(personal: races, archive: [first, wrongTime]))
    }

    @Test
    func winnerEvidenceRequiresANamedUnambiguousFirstPlace() {
        let winner = DriverResult(id: 1, position: "1", name: "Пилот", kart: nil, laps: 10, bestLap: "32.519", nickname: "RK")
        let namesake = DriverResult(id: 2, position: "1", name: "RK", kart: nil, laps: 10, bestLap: "33.000")
        #expect(PilotRaceMatch.winner(in: HeatDetails(drivers: [winner]), named: "rk")?.id == winner.id)
        #expect(PilotRaceMatch.winner(in: HeatDetails(drivers: [winner]), named: "R") == nil)
        #expect(PilotRaceMatch.winner(in: HeatDetails(drivers: [winner, namesake]), named: "RK") == nil)
    }

    @Test
    func extendedPilotHistoryUsesCalendarDaysAndExactDriverLinks() throws {
        let pilot = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 21))
        let card = """
        <h2>Пилот</h2><script id="calendar-heatmap-data" type="application/json">
        {"minDate":"2026-10-01","values":{"2026-11-24":46,"2026-11-22":0,"2026-10-27":60}}
        </script>
        """
        let profile = try TimingProfileParser.parse(card, reference: pilot)
        #expect(profile.activityDays.map { $0.formatted(ArchiveTime.archiveDate) } == ["24.11.2026", "27.10.2026"])
        let archive = """
        <a href="/tracks/premium/heats/12"><strong>Финал</strong></a>
        <a href="/tracks/premium/drivers/121">Пилот</a>
        <a href="/tracks/premium/heats/11"><strong>Квалификация</strong></a>
        <a href="/tracks/premium/drivers/21">Пилот</a>
        <a href="/tracks/premium/heats/10"><strong>Тренировка</strong></a>
        <a href="/tracks/narvskaya/drivers/21">Пилот</a>
        """
        let rosters = TimingArchiveParser.listedDrivers(on: .premium, in: archive, url: TimingArchiveParser.archiveURL(for: .premium))
        #expect(rosters[11] == [pilot])
        #expect(rosters[12]?.map(\.id) == [121])
        #expect(rosters[10]?.isEmpty == true)
        #expect(rosters.filter { $0.value.contains(pilot) }.count == 1)
    }
}

struct ActivityBoxVenueRoutingTests {
    private final class LockingStorage: ActivityBoxTrackStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var locked = false
        let data: Data
        init(_ value: ActivityBoxSession) throws { data = try JSONEncoder().encode(value) }
        func lockPhone() { lock.withLock { locked = true } }
        func load(for track: RaceTrack) throws -> Data? {
            guard !lock.withLock({ locked }) else { throw ActivityBoxAccountError.storage }
            return track == .premium ? data : nil
        }
        func save(_ data: Data, for track: RaceTrack) throws { throw ActivityBoxAccountError.storage }
        func remove(for track: RaceTrack) {}
    }

    @Test func lockedTimingReconnectUsesOnlyTheActiveClubUntilEngineerStops() async throws {
        let routes = ["livetiming.settings": "live", "ranking.settingsV2": "rank-settings", "ranking.recordsV2": "records"]
            .mapValues { ActivityBoxSession.Route(method: "GET", url: "api/\($0)/{clientKey}") }
        var session = ActivityBoxSession(host: "mobile-api8.sms-timing.com", venue: "premium", accessToken: "fixture",
                                         version: "fixture", routes: routes, deviceToken: "device-premium")
        session.scannedCode = "fixture"
        let storage = try LockingStorage(session)
        let client = ActivityBoxAccountClient(http: VenueTransport(venue: "premium", includesRankings: true), keychain: storage)
        let service: any ActivityBoxAccounts = client
        await service.setEngineerTrack(.premium)
        #expect(await client.timingSession?.session.scannedCode == nil)
        storage.lockPhone()
        #expect(try await client.liveEndpoint(on: .premium).subscription == "START RACE 1@premium")
        #expect(await client.racePortraits(on: .premium, startedAt: .now) != nil)
        #expect(try await service.engineerRankings(on: .premium)?.first?.pilotID == "21")
        await #expect(throws: ActivityBoxAccountError.storage) { try await service.pilotRankings(on: .premium, period: .week) }
        await #expect(throws: ActivityBoxAccountError.storage) { try await service.engineerRankings(on: .revo) }
        await #expect(throws: ActivityBoxAccountError.storage) { try await client.liveEndpoint(on: .revo) }
        await #expect(throws: ActivityBoxAccountError.storage) { try await client.recentRaces(on: .premium) }
        await service.setEngineerTrack(nil)
        await #expect(throws: ActivityBoxAccountError.storage) { try await service.engineerRankings(on: .premium) }
        await #expect(throws: ActivityBoxAccountError.storage) { try await client.liveEndpoint(on: .premium) }
    }

    @Test(arguments: [RaceTrack.narvskaya, .drive, .pulkovo, .revo])
    func readsTheSelectedVenuesHistoryAndLiveSettings(track: RaceTrack) async throws {
        let venue = track.rawValue
        let transport = VenueTransport(venue: venue, includesRankings: track.usesActivityBox)
        let routes = [
            "activity-history.list": "history", "livetiming.settings": "live",
            "racestatistics.session": "session", "activity-history.details": "details",
            "ranking.settingsV2": "rank-settings", "ranking.recordsV2": "records", "person.picture": "photo"
        ].mapValues { ActivityBoxSession.Route(method: "GET", url: "api/\($0)/{clientKey}") }
        let session = ActivityBoxSession(host: "mobile-api8.sms-timing.com", venue: venue, accessToken: "fixture",
                                         version: "fixture", routes: routes, deviceToken: "device-\(venue)")
        let keychain = ReadOnlySessionStorage(sessions: [track: try JSONEncoder().encode(session)])
        let client = ActivityBoxAccountClient(http: transport, keychain: keychain)

        let history = try await client.recentRaces(on: track)
        #expect(history?.map(\.id) == ["race", "older"])
        let protocols = try #require(try await client.personalProtocols(on: track))
        #expect(protocols.map(\.id) == ["race", "older"])
        #expect(protocols.filter { $0.matches("  вТоРоЙ ") }.map(\.id) == ["race"])
        #expect(ActivityBoxProtocolPilotMatch.find("второй", in: protocols).first?.id == "250")
        #expect(try await client.personalProtocols(on: track, limit: 1)?.map(\.id) == ["race"])
        if track == .revo {
            #expect(protocols.first?.matches("Без кругов") == true)
            let race = try #require(history?.first)
            let results = try await client.race(race, on: track)
            #expect(results.drivers.map(\.name) == ["Второй пилот", "Без кругов"])
            #expect(results.drivers.first?.activityBoxPersonID == "250")
        }
        #expect(protocols.last?.participants == nil)
        #expect(protocols.last?.matches("Старый заезд") == true)
        let endpoint = try await client.liveEndpoint(on: track)
        #expect(endpoint.subscription == "START RACE 1@\(venue)")
        let directory = try #require(try await client.pilotDirectory(on: track))
        let winner = try #require(directory.matching("15").first)
        #expect(winner.name == "Победитель")
        #expect(winner.portraitRecord == nil)
        #expect(await client.racingPortrait(personID: winner.id, on: track) == Data([255, 216, 255]))
        #expect(directory.matching("21").isEmpty == (track == .drive))
        #expect(directory.hasMissingSources == (track == .drive))
        if track.usesActivityBox {
            let extra = try #require(directory.matching("Supplemental").first)
            #expect(extra.bestLap == nil)
            #expect(extra.lapTimes.isEmpty)
        }
        #expect(try await client.recentRaces(on: .premium) == nil)
    }

    @Test
    func indexSharesSettingsAndSurvivesOneFailedWindow() async throws {
        let routes = ["ranking.settingsV2": "rank-settings", "ranking.recordsV2": "records"]
            .mapValues { ActivityBoxSession.Route(method: "GET", url: "api/\($0)/{clientKey}") }
        let session = ActivityBoxSession(host: "mobile-api8.sms-timing.com", venue: "revo", accessToken: "fixture",
                                         version: "fixture", routes: routes, deviceToken: "device-revo")
        let storage = ReadOnlySessionStorage(sessions: [.revo: try JSONEncoder().encode(session)])
        let transport = IndexTransport()
        let client = ActivityBoxAccountClient(http: transport, keychain: storage)
        let rows = try #require(try await client.indexRankings(on: .revo, plan: .weeklyLaps))
        #expect(Set(rows.compactMap(\.personId)) == ["21", "23"])
        #expect(await transport.calls == ["settings", "0:7", "0:7", "1:7"])
        _ = try await client.indexRankings(on: .revo, plan: .shortPeriods)
        #expect(await transport.calls.suffix(4) == ["settings", "1:4", "1:5", "1:5"])
        _ = try await client.indexRankings(on: .revo, plan: .weeklyPoints)
        #expect(await transport.calls.suffix(4) == ["settings", "0:7", "1:7", "1:7"])
        let intervals = await transport.intervals
        try #require(intervals.count == 9)
        #expect(intervals[0].lowerBound == intervals[1].upperBound)
        #expect(intervals[3].lowerBound == intervals[4].upperBound)
        #expect(intervals[4].lowerBound == intervals[5].upperBound)
        #expect(intervals[6] == intervals[7])
        #expect(intervals[7].lowerBound == intervals[8].upperBound)
    }

    private actor IndexTransport: HTTPTransport {
        var calls: [String] = []
        var intervals: [ClosedRange<Date>] = []

        func data(for request: URLRequest, retry: Bool) async throws -> Data {
            let url = try #require(request.url)
            if url.path.contains("rank-settings") {
                calls.append("settings")
            } else {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let parameters = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
                let start = try #require(ActivityBoxDate.parse(parameters["startDate"]))
                let end = try #require(ActivityBoxDate.parse(parameters["endDate"]))
                intervals.append(start...end)
                let days = Int(end.timeIntervalSince(start) / 86_400)
                calls.append("\(parameters["sorting"] ?? "-"):\(days)")
                if calls.count == 3 { throw HTTPResponseError(status: 503) }
            }
            return try await VenueTransport(venue: "revo", includesRankings: true).data(for: request, retry: retry)
        }
    }

    private struct ReadOnlySessionStorage: ActivityBoxTrackStorage {
        let sessions: [RaceTrack: Data]

        func load(for track: RaceTrack) -> Data? { sessions[track] }
        func save(_ data: Data, for track: RaceTrack) throws { throw ActivityBoxAccountError.storage }
        func remove(for track: RaceTrack) throws { throw ActivityBoxAccountError.storage }
    }

    private struct VenueTransport: HTTPTransport {
        let venue: String
        let includesRankings: Bool

        func data(for request: URLRequest, retry: Bool) async throws -> Data {
            guard request.url?.host == "mobile-api8.sms-timing.com",
                  request.url?.lastPathComponent == venue,
                  request.value(forHTTPHeaderField: "X-Fast-DeviceToken") == "device-\(venue)" else {
                throw URLError(.unsupportedURL)
            }
            let payload: String
            switch request.url?.deletingLastPathComponent().lastPathComponent {
            case "history":
                payload = """
                [{"id":"race","date":"2026-12-01","winner":"Победитель","winnerPersonId":"15"},
                 {"id":"older","date":"2026-11-01","name":"Старый заезд"}]
                """
            case "details" where venue == "revo" && request.url?.query == "sessionId=race":
                payload = """
                {"id":"race","participants":[{"id":"entrant-1","alias":"Второй пилот","position":2,"personId":250},
                                             {"id":"entrant-2","alias":"Без кругов","position":6}]}
                """
            case "session" where request.url?.query == "sessionId=race":
                payload = #"[{"id":"entrant-1","alias":"Второй пилот","position":2,"personId":250}]"#
            case "live":
                payload = #"{"settings":{"host":"webserver8.sms-timing.com","wssPort":10015},"resources":[{"resourceId":"RACE 1"}]}"#
            case "rank-settings" where includesRankings:
                payload = #"{"resources":[{"id":"resource"}]}"#
            case "records" where includesRankings && request.url?.query?.contains("sorting=1") == true
                && request.url?.query?.contains("startDate=") == true:
                payload = #"[{"position":1,"participant":"Supplemental","personId":"23","score":"30.000"}]"#
            case "records" where includesRankings:
                payload = #"[{"position":1,"participant":"Пилот","personId":"21","score":"31.000"}]"#
            case "photo" where request.url?.query == "personId=15&width=256&height=256":
                return Data([255, 216, 255])
            default:
                throw HTTPResponseError(status: 404)
            }
            return Data(payload.utf8)
        }
    }
}

struct ActivityBoxCachedAccountTests {
    @Test
    func restoresPersonalProfilesForSeparateTracksAcrossClientRestarts() async throws {
        let sessions = try makeSessions()
        let cache = MemoryTrackStorage()
        let online = ActivityBoxAccountClient(http: ProfileTransport(), keychain: sessions, profileCache: cache)

        #expect(try await online.account(on: .premium)?.profile.personId == "pilot-premium")
        #expect(try await online.account(on: .narvskaya)?.profile.personId == "pilot-narvskaya")

        let offline = ActivityBoxAccountClient(http: ProfileTransport(offline: true), keychain: sessions, profileCache: cache)
        #expect(try await offline.hasSavedSession(on: .premium))
        #expect(try await offline.hasSavedSession(on: .narvskaya))
        #expect(try await offline.cachedAccount(on: .premium)?.profile.personId == "pilot-premium")
        #expect(try await offline.cachedAccount(on: .narvskaya)?.profile.personId == "pilot-narvskaya")
        await #expect(throws: URLError.self) { try await offline.account(on: .premium) }
        #expect(try await offline.cachedAccount(on: .premium)?.profile.personId == "pilot-premium")
        #expect(try await offline.cachedAccount(on: .drive) == nil)

        try await offline.signOut(on: .premium)
        #expect(try await offline.cachedAccount(on: .premium) == nil)
        #expect(try await offline.cachedAccount(on: .narvskaya)?.profile.personId == "pilot-narvskaya")
    }

    @Test
    func preservesSavedProfilesOnForbiddenAndClearsOnlyAnExpiredTrack() async throws {
        let sessions = try makeSessions()
        let cache = MemoryTrackStorage()
        let online = ActivityBoxAccountClient(http: ProfileTransport(), keychain: sessions, profileCache: cache)
        _ = try await online.account(on: .premium)
        _ = try await online.account(on: .narvskaya)

        let rejected = ActivityBoxAccountClient(http: ProfileTransport(profileErrors: [.premium: 401, .narvskaya: 403]),
                                                keychain: sessions, profileCache: cache)
        await #expect(throws: HTTPResponseError.self) { try await rejected.account(on: .narvskaya) }
        #expect(try await rejected.hasSavedSession(on: .narvskaya))
        #expect(try await rejected.cachedAccount(on: .narvskaya)?.profile.personId == "pilot-narvskaya")
        #expect(try await rejected.account(on: .premium) == nil)
        #expect(try await rejected.hasSavedSession(on: .premium) == false)
        #expect(cache.load(for: .premium) == nil)
        #expect(try await rejected.hasSavedSession(on: .narvskaya))
    }

    @Test
    func renewalKeepsTheLastVerifiedProfileEvenIfTheNextRequestFails() async throws {
        let sessions = MemoryTrackStorage()
        let codes = MemoryTrackStorage()
        let cache = MemoryTrackStorage()
        let server = SignInTransport()
        let client = ActivityBoxAccountClient(http: server, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        try await client.requestCode(email: "pilot@example.com", device: .phone, on: .premium)
        try await client.confirm(code: "code1234", on: .premium)
        let first = try await client.account(on: .premium)
        await server.expireDevice()
        await server.setProfileUnavailable(true)
        await #expect(throws: HTTPResponseError.self) { try await client.account(on: .premium) }
        let restored = ActivityBoxAccountClient(http: server, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        let preview = try #require(try await restored.cachedAccount(on: .premium))
        #expect(preview.profile.personId == first?.profile.personId)
        #expect(preview.historyUnavailable && preview.races.isEmpty)
        #expect(preview.raceLicenseQR == first?.raceLicenseQR)
        #expect(await server.deviceKinds.count == 2)
        await server.setProfileUnavailable(false)
        #expect(try await restored.account(on: .premium)?.historyUnavailable == false)
        #expect(await server.deviceKinds.count == 2)
        try await restored.signOut(on: .premium)
        #expect(try await restored.cachedAccount(on: .premium) == nil)
    }

    @Test
    func profileAndWidgetShareConcurrentReadsButLaterVisitsStillRefresh() async throws {
        let server = SignInTransport()
        let client = ActivityBoxAccountClient(http: server, keychain: MemoryTrackStorage(),
                                              profileCache: MemoryTrackStorage(), signInCodeStore: MemoryTrackStorage())
        try await client.requestCode(email: "pilot@example.com", device: .phone, on: .premium)
        try await client.confirm(code: "code1234", on: .premium)
        await server.setSlowProfile()
        async let profile = client.account(on: .premium)
        async let widget = client.account(on: .premium)
        let (one, two) = try await (profile, widget)
        #expect(one?.profile.personId == "fixture-pilot" && one?.profile.personId == two?.profile.personId)
        #expect(await server.profileReads == 1)
        #expect(await server.historyReads == 1)
        _ = try await client.account(on: .premium)
        #expect(await server.profileReads == 2)
        #expect(await server.historyReads == 2)
    }

    @Test
    func legacySignInSurvivesItsFirstTokenRotationWithoutChangingPilot() async throws {
        let server = SignInTransport()
        let sessions = MemoryTrackStorage()
        let codes = MemoryTrackStorage()
        let cache = MemoryTrackStorage()
        let client = ActivityBoxAccountClient(http: server, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        try await client.requestCode(email: "pilot@example.com", device: .phone, on: .premium)
        try await client.confirm(code: "code1234", on: .premium)
        let first = try #require(try await client.account(on: .premium))
        var old = try #require(try await client.savedSession(on: .premium))
        old.authorizationID = nil
        sessions.save(try JSONEncoder().encode(old), for: .premium)
        ActivityBoxProfileCache(storage: cache).save(first.profile, for: old, on: .premium)
        await server.expireDevice()
        let restored = ActivityBoxAccountClient(http: server, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        #expect(try await restored.cachedAccount(on: .premium)?.profile.personId == first.profile.personId)
        #expect(try await restored.account(on: .premium)?.profile.personId == first.profile.personId)
        #expect(try await restored.savedSession(on: .premium)?.authorizationID != nil)
        #expect(await server.deviceKinds.count == 2)
    }

    @Test
    func signingOutDuringProfileLoadCannotRestoreTheAccountOrItsPreview() async throws {
        let server = SignInTransport()
        let cache = MemoryTrackStorage()
        let client = ActivityBoxAccountClient(http: server, keychain: MemoryTrackStorage(),
                                              profileCache: cache, signInCodeStore: MemoryTrackStorage())
        try await client.requestCode(email: "pilot@example.com", device: .phone, on: .premium)
        try await client.confirm(code: "code1234", on: .premium)
        await server.setSlowProfile()
        let read = Task { try await client.account(on: .premium) }
        try await server.waitForProfile()
        try await client.signOut(on: .premium)
        await #expect(throws: CancellationError.self) { try await read.value }
        #expect(try await client.cachedAccount(on: .premium) == nil)
        #expect(try await !client.hasSavedSession(on: .premium))
        #expect(cache.load(for: .premium) == nil)
    }

    @Test
    func cancellingOneProfileReaderAllowsTheOtherToFinish() async throws {
        let server = SignInTransport()
        let client = ActivityBoxAccountClient(http: server, keychain: MemoryTrackStorage(),
                                              profileCache: MemoryTrackStorage(), signInCodeStore: MemoryTrackStorage())
        try await client.requestCode(email: "pilot@example.com", device: .phone, on: .premium)
        try await client.confirm(code: "code1234", on: .premium)
        await server.setSlowProfile()
        let widget = Task { try await client.account(on: .premium) }
        try await server.waitForProfile()
        widget.cancel()
        #expect(try await client.account(on: .premium)?.profile.personId == "fixture-pilot")
        await #expect(throws: CancellationError.self) { try await widget.value }
        #expect(await server.profileReads == 1)
        #expect(await server.historyReads == 1)
    }

    @Test
    func cachedProfileDoesNotFollowAReplacedAuthorizationWithTheSameDeviceToken() async throws {
        let sessions = try makeSessions()
        let cache = MemoryTrackStorage()
        let client = ActivityBoxAccountClient(http: ProfileTransport(), keychain: sessions, profileCache: cache)
        _ = try await client.account(on: .premium)
        let data = try #require(sessions.load(for: .premium))
        var session = try JSONDecoder().decode(ActivityBoxSession.self, from: data)
        session.authorizationID = UUID()
        sessions.save(try JSONEncoder().encode(session), for: .premium)

        #expect(try await client.hasSavedSession(on: .premium))
        #expect(try await client.cachedAccount(on: .premium) == nil)
    }

    @Test
    func recoversRaceLicenseForAnExistingSessionAndKeepsItScopedToTheTrack() async throws {
        let sessions = try makeSessions(includesRaceLicenseStatus: true)
        let cache = MemoryTrackStorage()
        let saved = try #require(sessions.load(for: .premium))
        var legacy = try JSONDecoder().decode(ActivityBoxSession.self, from: saved)
        legacy.raceLicenseTag = "oldcode1"
        sessions.save(try JSONEncoder().encode(legacy), for: .premium)
        #expect(legacy.raceLicenseQR == nil)
        let tag = "00000000-0000-4000-8000-000000000001"
        let transport = ProfileTransport(raceLicenseTags: [.premium: tag, .narvskaya: "short-tag"])
        let client = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache)

        let expected = "https://smstim.in?[\"premium\",\"\(tag)\"]"
        #expect(try await client.account(on: .premium)?.raceLicenseQR == expected)
        #expect(try await client.account(on: .narvskaya)?.raceLicenseQR == nil)
        let report = await client.raceLicenseDebugReport(on: .premium)
        #expect(report.contains("hasPerson: true"))
        #expect(report.contains("tag: UUID"))
        #expect(report.contains("QR tag saved"))
        #expect(!report.contains(tag))
        #expect(!report.contains("pilot-premium"))
        #expect(!report.contains("device-premium"))
        #expect(!report.contains("smstim.in"))

        let offline = ActivityBoxAccountClient(http: ProfileTransport(offline: true), keychain: sessions, profileCache: cache)
        #expect(try await offline.cachedAccount(on: .premium)?.raceLicenseQR == expected)
        try await offline.signOut(on: .premium)
        #expect(try await offline.cachedAccount(on: .premium) == nil)
    }

    @Test(arguments: [RaceTrack.narvskaya, .premium])
    func showsRaceLicenseFromTheShortTagReturnedOnSignIn(track: RaceTrack) async throws {
        let sessions = MemoryTrackStorage()
        let cache = MemoryTrackStorage()
        let codes = MemoryTrackStorage()
        let (venue, tag) = track == .narvskaya ? ("pitstopnarvskaya", "Abcd1234") : ("pitstoppremium", "fixturetag123")
        let transport = SignInTransport(venue: venue, tag: tag)
        let client = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)

        try await client.requestCode(email: "rider@example.com", device: .phone, on: track)
        try await client.confirm(code: "code1234", on: track)

        let reopened = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        let account = try await reopened.account(on: track)
        #expect(account?.raceLicenseQR == #"https://smstim.in?["\#(venue)","\#(tag)"]"#)
        #expect(account?.raceLicenseSignInCode == "code1234")
        #expect(try await reopened.cachedAccount(on: track)?.raceLicenseSignInCode == "code1234")
        let report = await reopened.raceLicenseDebugReport(on: track)
        #expect(report.contains("QR available: yes"))
        #expect(!report.contains(tag))
        #expect(!report.contains("code1234"))
    }

    @Test
    func licenseSignInIsScopedAndVerified() async throws {
        let sessions = MemoryTrackStorage()
        let transport = SignInTransport()
        let client = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: MemoryTrackStorage(),
                                              signInCodeStore: MemoryTrackStorage())
        let qr = #"https://smstim.in?["pitstoppremium","code1234"]"#
        #expect(LicenseScan("https://example.com?code1234") == nil)
        #expect(LicenseScan("https://smstim.in?%5B%22pitstoppremium%22,%22code1234%22%5D")?.code == "code1234")
        #expect(LicenseScan.transferPayload(license: qr, code: "code1234") == nil)
        #expect(LicenseScan.transferPayload(license: qr, code: "other123") == "KartingSPb:login:1:pitstoppremium:other123")
        await #expect(throws: LicenseScan.Failure.club) {
            try await client.signIn(scannedQR: qr, device: .phone, on: .revo, remember: true)
        }
        #expect(await transport.loginInputs.isEmpty)
        await #expect(throws: LicenseScan.Failure.rejected) {
            try await client.signIn(scannedQR: "KartingSPb:login:1:pitstoppremium:other123", device: .phone, on: .premium, remember: true)
        }
        #expect(sessions.load(for: .premium) == nil)
        try await client.signIn(scannedQR: qr, device: .phone, on: .premium, remember: false)
        #expect(sessions.load(for: .premium) == nil)
        #expect(try await client.account(on: .premium)?.raceLicenseSignInCode == "code1234")
        try await client.signOut(on: .premium)
        try await client.signIn(scannedQR: qr, device: .phone, on: .premium, remember: true)
        await transport.expireDevice()
        #expect(try await client.account(on: .premium)?.raceLicenseSignInCode == "code1234")
        try await client.signOut(on: .premium)
        #expect(sessions.load(for: .premium) == nil)
    }

    @Test
    func signInEmailIsAvailableOnAnotherTrackOnlyAfterConfirmation() async throws {
        let sessions = MemoryTrackStorage()
        let cache = MemoryTrackStorage()
        let codes = MemoryTrackStorage()
        let transport = SignInTransport()
        let client = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)

        #expect(await client.suggestedSignInEmail(for: .narvskaya) == nil)
        try await client.requestCode(email: " Rider@Example.com ", device: .phone, on: .premium)
        #expect(await client.suggestedSignInEmail(for: .narvskaya) == nil)
        try await client.confirm(code: "code1234", on: .premium)
        let report = await client.raceLicenseDebugReport(on: .premium)
        #expect(report.contains("login.basicLogin (confirmation): HTTP 2xx"))
        #expect(report.contains("loggedIn: true"))
        #expect(!report.contains("code1234"))
        #expect(!report.contains("rider@example.com"))

        let reopened = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        #expect(await reopened.suggestedSignInEmail(for: .narvskaya) == "rider@example.com")
        #expect(await reopened.suggestedSignInEmail(for: .premium) == "rider@example.com")
        #expect(await transport.loginInputs == ["rider@example.com", "code1234"])
        try await reopened.signOut(on: .premium)
        #expect(await reopened.suggestedSignInEmail(for: .narvskaya) == nil)
    }

    @Test
    func reusesConfirmedCodeAfterSignOutWithoutRequestingEmail() async throws {
        let sessions = MemoryTrackStorage()
        let cache = MemoryTrackStorage()
        let codes = MemoryTrackStorage()
        let transport = SignInTransport()
        let client = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        try await client.requestCode(email: "rider@example.com", device: .phone, on: .premium)
        #expect(await client.savedSignInCode(for: "rider@example.com", on: .premium) == nil)
        try await client.confirm(code: "code1234", on: .premium)
        try await client.signOut(on: .premium)

        let reopened = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        #expect(await reopened.suggestedSignInEmail(for: .premium) == "rider@example.com")
        #expect(await reopened.savedSignInCode(for: " Rider@Example.com ", on: .premium) == "code1234")
        #expect(await reopened.savedSignInCode(for: "other@example.com", on: .premium) == nil)
        #expect(await reopened.savedSignInCode(for: "rider@example.com", on: .narvskaya) == nil)
        await #expect(throws: ActivityBoxAccountError.self) {
            try await reopened.signIn(withSavedCode: "code1234", email: "other@example.com", device: .phone, on: .premium)
        }
        try await reopened.signIn(withSavedCode: "code1234", email: "rider@example.com", device: .phone, on: .premium)
        #expect(await transport.loginInputs == ["rider@example.com", "code1234", "code1234"])
        #expect(try await reopened.hasSavedSession(on: .premium))

        try await reopened.forgetSignInCode(for: "rider@example.com", on: .premium)
        #expect(await reopened.savedSignInCode(for: "rider@example.com", on: .premium) == nil)
        #expect(try await reopened.hasSavedSession(on: .premium))
    }

    @Test
    func replacesARejectedSavedCodeOnlyAfterTheNewCodeSucceeds() async throws {
        let transport = SignInTransport()
        let client = ActivityBoxAccountClient(http: transport, keychain: MemoryTrackStorage(),
                                              profileCache: MemoryTrackStorage(), signInCodeStore: MemoryTrackStorage())
        let email = "rider@example.com"
        try await client.requestCode(email: email, device: .phone, on: .premium)
        try await client.confirm(code: "code1234", on: .premium)
        try await client.signOut(on: .premium)
        await transport.setAcceptedCode("newcode1")

        await #expect(throws: ActivityBoxAccountError.self) {
            try await client.signIn(withSavedCode: "code1234", email: email, device: .phone, on: .premium)
        }
        #expect(await client.savedSignInCode(for: email, on: .premium) == "code1234")
        #expect(await transport.loginInputs == [email, "code1234", "code1234"])

        try await client.requestCode(email: email, device: .phone, on: .premium)
        try await client.confirm(code: "newcode1", on: .premium)
        #expect(await client.savedSignInCode(for: email, on: .premium) == "newcode1")
    }

    @Test
    func suggestsTheMostRecentlyConfirmedAddressFromSavedTracks() async throws {
        let sessions = try makeSessions()
        for (track, date) in [(RaceTrack.premium, Date(timeIntervalSince1970: 1)), (.narvskaya, Date(timeIntervalSince1970: 2))] {
            let data = try #require(sessions.load(for: track))
            var session = try JSONDecoder().decode(ActivityBoxSession.self, from: data)
            session.signInAddress = .init(email: "\(track.rawValue)@example.com", verifiedAt: date)
            sessions.save(try JSONEncoder().encode(session), for: track)
        }
        let client = ActivityBoxAccountClient(http: ProfileTransport(offline: true), keychain: sessions, profileCache: MemoryTrackStorage())

        #expect(await client.suggestedSignInEmail(for: .drive) == "narvskaya@example.com")
        #expect(await client.suggestedSignInEmail(for: .narvskaya) == "premium@example.com")
    }

    @Test
    func canRecoverAnEmailFromTheAuthenticatedProfileOfAnOlderSession() async throws {
        let sessions = try makeSessions()
        let cache = MemoryTrackStorage()
        let online = ActivityBoxAccountClient(http: ProfileTransport(profileEmail: "Rider@example.com"), keychain: sessions, profileCache: cache)
        #expect(await online.suggestedSignInEmail(for: .narvskaya) == "rider@example.com")

        let offline = ActivityBoxAccountClient(http: ProfileTransport(offline: true), keychain: sessions, profileCache: cache)
        #expect(await offline.suggestedSignInEmail(for: .narvskaya) == "rider@example.com")
    }

    @Test
    func recoversAnEmailFromTheOlderProfileMethodWhenV2OmitsIt() async throws {
        let sessions = try makeSessions(includesLegacyProfile: true)
        let cache = MemoryTrackStorage()
        let client = ActivityBoxAccountClient(http: ProfileTransport(legacyProfileEmail: "Rider@example.com"),
                                              keychain: sessions, profileCache: cache)
        #expect(await client.suggestedSignInEmail(for: .narvskaya) == "rider@example.com")
        #expect(try await client.needsSignInEmail(on: .premium) == false)

        let offline = ActivityBoxAccountClient(http: ProfileTransport(offline: true), keychain: sessions, profileCache: cache)
        #expect(await offline.suggestedSignInEmail(for: .narvskaya) == "rider@example.com")
    }

    @Test
    func remembersAnAddressForAnExistingLoginWithoutStartingAnotherLogin() async throws {
        let sessions = try makeSessions()
        let client = ActivityBoxAccountClient(http: ProfileTransport(offline: true), keychain: sessions, profileCache: MemoryTrackStorage())
        #expect(try await client.needsSignInEmail(on: .premium))
        #expect(await client.suggestedSignInEmail(for: .narvskaya) == nil)

        try await client.rememberSignInEmail(" Rider@example.com ", on: .premium)

        #expect(try await client.hasSavedSession(on: .premium))
        #expect(try await client.needsSignInEmail(on: .premium) == false)
        #expect(await client.suggestedSignInEmail(for: .narvskaya) == "rider@example.com")
        await #expect(throws: ActivityBoxAccountError.self) { try await client.rememberSignInEmail("rider@example.com", on: .drive) }
    }

    @Test
    func renewsAnExpiredSessionOnceAcrossConcurrentReadsWithoutAnEmailRequest() async throws {
        let sessions = MemoryTrackStorage()
        let codes = MemoryTrackStorage()
        let cache = MemoryTrackStorage()
        let transport = SignInTransport()
        let first = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        let email = "rider@example.com"
        try await first.requestCode(email: email, device: .tablet, on: .premium)
        try await first.confirm(code: "code1234", on: .premium)
        await transport.expireDevice()
        let reopened = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)

        async let profile = reopened.account(on: .premium)
        async let history = reopened.recentRaces(on: .premium)
        let (account, races) = try await (profile, history)
        #expect(account?.profile.personId == "fixture-pilot")
        #expect(races?.isEmpty == true)
        #expect(await transport.loginInputs == [email, "code1234", "code1234"])
        #expect(await transport.deviceKinds == ["2", "2"])

        try await reopened.signOut(on: .premium)
        #expect(try await reopened.account(on: .premium) == nil)
        #expect(await reopened.savedSignInCode(for: email, on: .premium) == "code1234")
        #expect(await transport.loginInputs == [email, "code1234", "code1234"])
    }

    @Test
    func keepsCredentialsOnOutageAndPromptsOnlyAfterCodeRejection() async throws {
        let transport = SignInTransport()
        let client = ActivityBoxAccountClient(http: transport, keychain: MemoryTrackStorage(),
                                              profileCache: MemoryTrackStorage(), signInCodeStore: MemoryTrackStorage())
        let email = "rider@example.com"
        try await client.requestCode(email: email, device: .phone, on: .premium)
        try await client.confirm(code: "code1234", on: .premium)
        await transport.expireDevice()
        await transport.setConfirmationUnavailable(true)

        await #expect(throws: HTTPResponseError.self) { try await client.account(on: .premium) }
        #expect(try await client.hasSavedSession(on: .premium))
        #expect(await client.savedSignInCode(for: email, on: .premium) == "code1234")

        await transport.setConfirmationUnavailable(false)
        await transport.setAcceptedCode("newcode1")
        #expect(try await client.account(on: .premium) == nil)
        #expect(try await client.hasSavedSession(on: .premium) == false)
        #expect(await client.savedSignInCode(for: email, on: .premium) == nil)
        #expect(await client.suggestedSignInEmail(for: .premium) == email)
        #expect(try await client.recentRaces(on: .premium) == nil)
        #expect(await transport.loginInputs == [email, "code1234", "code1234"])
    }

    @Test
    func temporarySignInStaysInMemoryThroughRenewal() async throws {
        let sessions = MemoryTrackStorage()
        let codes = MemoryTrackStorage()
        let cache = MemoryTrackStorage()
        let transport = SignInTransport()
        let client = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        let email = "rider@example.com"
        try await client.requestCode(email: email, device: .phone, on: .premium)
        try await client.confirm(code: "code1234", on: .premium, remember: false)
        #expect(try await client.hasSavedSession(on: .premium))
        await transport.expireDevice()
        #expect(try await client.account(on: .premium)?.profile.personId == "fixture-pilot")
        #expect(sessions.load(for: .premium) == nil)
        #expect(codes.load(for: .premium) == nil)
        #expect(cache.load(for: .premium) == nil)
        let reopened = ActivityBoxAccountClient(http: transport, keychain: sessions, profileCache: cache, signInCodeStore: codes)
        #expect(try await !reopened.hasSavedSession(on: .premium))
        try await client.signOut(on: .premium)
        #expect(try await !client.hasSavedSession(on: .premium))
    }

    @Test
    func optingOutReplacesSavedCodeAndResetClearsAllClubs() async throws {
        let sessions = MemoryTrackStorage()
        let codes = MemoryTrackStorage()
        let cache = MemoryTrackStorage()
        let client = ActivityBoxAccountClient(http: SignInTransport(), keychain: sessions, profileCache: cache, signInCodeStore: codes)
        let email = "rider@example.com"
        try await client.requestCode(email: email, device: .phone, on: .premium)
        try await client.confirm(code: "code1234", on: .premium)
        try await client.signOut(on: .premium)
        codes.save(Data([1]), for: .revo)
        try await client.signIn(withSavedCode: "code1234", email: email, device: .phone, on: .premium, remember: false)
        #expect(await client.savedSignInCode(for: email, on: .premium) == nil)
        #expect(codes.load(for: .revo) != nil)
        try await client.clearLocalData()
        #expect(codes.load(for: .revo) == nil)
        #expect(try await !client.hasSavedSession(on: .premium))
    }

    private func makeSessions(includesLegacyProfile: Bool = false, includesRaceLicenseStatus: Bool = false) throws -> MemoryTrackStorage {
        let storage = MemoryTrackStorage()
        var actions = ["person.profileV2": "profile", "activity-history.list": "history"]
        if includesLegacyProfile { actions["person.profile"] = "profile-legacy" }
        if includesRaceLicenseStatus { actions["person.hasPerson"] = "has-person" }
        let routes = actions
            .mapValues { ActivityBoxSession.Route(method: "GET", url: "api/\($0)/{clientKey}") }
        for track in [RaceTrack.premium, .narvskaya] {
            let session = ActivityBoxSession(host: "mobile-api8.sms-timing.com", venue: track.rawValue, accessToken: "fixture",
                                             version: "fixture", routes: routes, deviceToken: "device-\(track.rawValue)")
            storage.save(try JSONEncoder().encode(session), for: track)
        }
        return storage
    }

    private final class MemoryTrackStorage: ActivityBoxTrackStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [RaceTrack: Data] = [:]

        func load(for track: RaceTrack) -> Data? { lock.withLock { values[track] } }
        func save(_ data: Data, for track: RaceTrack) { lock.withLock { values[track] = data } }
        func remove(for track: RaceTrack) { lock.withLock { values[track] = nil } }
    }

    private struct ProfileTransport: HTTPTransport {
        var offline = false
        var profileErrors: [RaceTrack: Int] = [:]
        var profileEmail: String?
        var legacyProfileEmail: String?
        var raceLicenseTags: [RaceTrack: String] = [:]

        func data(for request: URLRequest, retry: Bool) async throws -> Data {
            if offline { throw URLError(.notConnectedToInternet) }
            guard let venue = request.url?.lastPathComponent, let track = RaceTrack(rawValue: venue),
                  request.value(forHTTPHeaderField: "X-Fast-DeviceToken") == "device-\(venue)" else {
                throw URLError(.unsupportedURL)
            }
            switch request.url?.deletingLastPathComponent().lastPathComponent {
            case "profile":
                if let status = profileErrors[track] { throw HTTPResponseError(status: status) }
                var profile = ["personId": "pilot-\(venue)", "name": "Пилот"]
                profile["email"] = profileEmail
                return try JSONEncoder().encode(profile)
            case "profile-legacy":
                guard let legacyProfileEmail else { throw HTTPResponseError(status: 404) }
                return try JSONSerialization.data(withJSONObject: ["PersonId": 15, "EmailAddress": legacyProfileEmail])
            case "history":
                return Data("[]".utf8)
            case "has-person":
                guard request.httpMethod == "GET", let url = request.url,
                      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                      query.count == 1, query.first?.name == "fallbackTag",
                      UUID(uuidString: query.first?.value ?? "") != nil else { throw URLError(.unsupportedURL) }
                var response: [String: Any] = ["hasPerson": true]
                response["tag"] = raceLicenseTags[track]
                return try JSONSerialization.data(withJSONObject: response)
            default:
                throw URLError(.unsupportedURL)
            }
        }
    }

    private actor SignInTransport: HTTPTransport {
        private(set) var loginInputs: [String] = []
        private(set) var deviceKinds: [String] = []
        private(set) var profileReads = 0
        private(set) var historyReads = 0
        private var profileUnavailable = false
        private var slowProfile = false
        private var acceptedCode = "code1234"
        private var acceptedDevice: String?
        private var confirmationUnavailable = false
        let venue: String
        let tag: String

        init(venue: String = "pitstoppremium", tag: String = "fixturetag123") {
            self.venue = venue
            self.tag = tag
        }

        func setAcceptedCode(_ code: String) { acceptedCode = code }
        func expireDevice() { acceptedDevice = nil }
        func setSlowProfile() { slowProfile = true }
        func waitForProfile() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while profileReads == 0 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(profileReads > 0)
        }
        func setProfileUnavailable(_ value: Bool) { profileUnavailable = value }
        func setConfirmationUnavailable(_ value: Bool) { confirmationUnavailable = value }

        func data(for request: URLRequest, retry: Bool) async throws -> Data {
            switch request.url?.path {
            case "/api/connectioninfo/encrypted":
                return Data(#"{"ClientKey":"\#(venue)","ServiceAddress":"mobile-api8.sms-timing.com","AccessToken":"fixture"}"#.utf8)
            case "/api/features/version/\(venue)":
                return Data("""
                {"version":"fixture","features":[
                  {"name":"device","actions":[{"name":"token","method":"GET","url":"api/device/{clientKey}"}]},
                  {"name":"login","actions":[{"name":"basicLogin","method":"POST","url":"api/login/{clientKey}"}]},
                  {"name":"person","actions":[{"name":"profileV2","method":"GET","url":"api/profile/{clientKey}"}]},
                  {"name":"activity-history","actions":[{"name":"list","method":"GET","url":"api/history/{clientKey}"}]}
                ]}
                """.utf8)
            case "/api/device/\(venue)":
                let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
                deviceKinds.append(query?.first { $0.name == "kind" }?.value ?? "")
                return try JSONEncoder().encode("fixture-device-\(deviceKinds.count)")
            case "/api/profile/\(venue)":
                guard let acceptedDevice, request.value(forHTTPHeaderField: "X-Fast-DeviceToken") == acceptedDevice else {
                    throw HTTPResponseError(status: 401)
                }
                profileReads += 1
                if slowProfile { try await Task.sleep(for: .milliseconds(100)) }
                if profileUnavailable { throw HTTPResponseError(status: 503) }
                return Data(#"{"personId":"fixture-pilot","name":"Пилот"}"#.utf8)
            case "/api/history/\(venue)":
                guard let acceptedDevice, request.value(forHTTPHeaderField: "X-Fast-DeviceToken") == acceptedDevice else {
                    throw HTTPResponseError(status: 401)
                }
                historyReads += 1
                return Data("[]".utf8)
            case "/api/login/\(venue)":
                guard request.httpMethod == "POST", let body = request.httpBody,
                      let input = try JSONDecoder().decode([String: String].self, from: body)["userInput"] else {
                    throw URLError(.badServerResponse)
                }
                if confirmationUnavailable { throw HTTPResponseError(status: 503) }
                loginInputs.append(input)
                if input == acceptedCode { acceptedDevice = request.value(forHTTPHeaderField: "X-Fast-DeviceToken") }
                return Data(input == acceptedCode
                    ? #"{"loggedIn":true,"tag":"\#(tag)","loginCode":"fixturepin123"}"#.utf8
                    : #"{"loggedIn":false}"#.utf8)
            default:
                throw URLError(.unsupportedURL)
            }
        }
    }
}

struct ActivityBoxResultsTests {
    @Test
    func searchesNonWinnersWithoutConflatingNamesakesOrRaceRowIDs() throws {
        let race = try summary()
        let roster = try ActivityBoxRaceParser.roster(in: Data("""
        {"participants":[
          {"id":"row1","alias":"Победитель","position":1},
          {"id":"row2","alias":"Mokhovikow","position":2,"personId":63000000000000123},
          {"id":"row3","alias":"Mokhovikow","position":3,"personId":"different"},
          {"id":"","alias":"Mokhovikow","position":4}
        ]}
        """.utf8))
        let protocolEntry = ActivityBoxProtocolEntry(race: race, roster: roster)

        #expect(Set(ActivityBoxProtocolPilotMatch.find("mokhovikow", in: [protocolEntry]).map(\.id)) == ["63000000000000123", "different"])
        #expect(ActivityBoxProtocolPilotMatch.find("row2", in: [protocolEntry]).isEmpty)
        #expect(ActivityBoxProtocolPilotMatch.unidentified("mokhovikow", in: [protocolEntry]).map(\.id) == [race.id])
    }

    @Test
    func rankingAndHistoryAcceptNumericIDsWithoutLosingOtherEntries() throws {
        let records = try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: Data("""
        [{"position":1,"participant":"Пилот","personId":63000000000000123},
         {"position":2,"participant":"Другой","personId":"known"}]
        """.utf8))
        let race = try JSONDecoder().decode(ActivityBoxRaceSummary.self, from: Data(#"{"id":"race","winnerPersonId":1234}"#.utf8))

        #expect(records.compactMap(\.pilotID) == ["63000000000000123", "known"])
        #expect(race.winnerPilotID == "1234")
    }

    @Test
    func personalTrendUsesDatedPersonalBestLapsAndOrdersThemChronologically() throws {
        let data = Data("""
        [
          {"id":"third","name":"Финал","date":"2026-12-03T22:32:00","bestTimeMs":"28000"},
          {"id":"unknown-date","date":"0001-01-01T00:00:00","bestTimeMs":"27000"},
          {"id":"no-lap","date":"2026-12-01T22:32:00"},
          {"id":"second","date":"2026-12-02T18:17:00+03:00","bestTime":"34.001"},
          {"id":"first","date":"2026-12-01T22:32:00","bestTimeMs":"32000","bestTime":"31.000"}
        ]
        """.utf8)

        let races = try ActivityBoxRaceSummary.decodeList(data)
        let trend = LapTrend(points: races.compactMap(\.personalLapTrendPoint))
        #expect(trend.points.map(\.id) == ["first", "second", "third"])
        #expect(trend.points.map(\.milliseconds) == [32000, 34001, 28000])
        #expect(trend.points.last?.title == "Финал")
        #expect(trend.runningAverages.map(\.id) == ["second", "third"])
        #expect(trend.runningAverages.map(\.milliseconds) == [33001, 31334])
    }

    @Test
    func historyUsesMillisecondsAndSortsUniqueSessions() throws {
        let data = Data("""
        [
          {"id":"old","date":"2026-12-01T22:32:00"},
          {"id":"new","date":"2026-12-02T18:17:00+03:00","bestTimeMs":"32456","bestTime":"32.000","finishPosition":2},
          {"id":"new","date":"2026-12-02T18:17:00+03:00"},
          {"id":"unknown","date":"0001-01-01T00:00:00"}
        ]
        """.utf8)
        let races = try ActivityBoxRaceSummary.decodeList(data)
        #expect(races.map(\.id) == ["new", "old", "unknown"])
        #expect(races.first?.personalBestTime == "32.456")
        #expect(races.first?.startedAt == ActivityBoxDate.parse("2026-12-02T15:17:00Z"))
        #expect(races.last?.startedAt == nil)
    }

    @Test
    func protocolUsesActualLapTimesAndAssociatesStringParticipantIDs() throws {
        let participants = Data("""
        [
          {"id":"driver-x","position":2,"alias":"Лена","totalPoints":6,"score":"32.100","scoreDefault":32100},
          {"id":"driver-y","position":1,"alias":"Миша","totalPoints":10,"score":"31.000","scoreDefault":31000}
        ]
        """.utf8)
        let laps = Data("""
        [
          {"participantId":"driver-x","lapNumber":1,"LapTimeMs":35500,"position":1,"startTime":"0001-01-01T00:00:00","kartNumber":"17"},
          {"participantId":"driver-x","lapNumber":2,"LapTimeMs":32100,"position":2,"startTime":"2026-12-02T18:17:00+03:00","kartNumber":18,"points":2},
          {"participantId":"driver-x","lapNumber":0,"LapTimeMs":12000,"position":0},
          {"participantId":"driver-y","lapNumber":1,"LapTimeMs":31000,"position":1}
        ]
        """.utf8)
        let details = try ActivityBoxRaceParser.details(summary(), results: participants, laps: laps, includeBestLapGaps: true)
        let driver = try #require(details.drivers.last)
        #expect(details.highlights.first?.value == "Миша")
        #expect(details.fastestDriver?.name == "Миша")
        #expect(driver.name == "Лена")
        #expect(driver.bestLapNumber == 2)
        #expect(driver.laps == 2)
        #expect(driver.kart == nil)
        #expect(driver.lapResults.first?.countsForRace == false)
        #expect(driver.lapResults.first?.position == nil)
        #expect(driver.lapResults.last?.labels == [String(localized: "Карт №\("18")"), String(localized: "Очки: \(2)")])
        #expect(driver.lapResults.last?.recordedAt == ActivityBoxDate.parse("2026-12-02T15:17:00Z"))
        #expect(driver.facts.first { $0.label == "Средний круг" }?.value == "33.800")
        #expect(driver.facts.first { $0.label == "До лучшего круга заезда" }?.value == "+1.100")
    }

    @Test
    func protocolKeepsResultsWhenLapDataIsUnavailableAndDoesNotConvertPointsToTime() throws {
        let participants = Data("""
        [
          {"id":"driver-x","position":1,"alias":"Лена","totalPoints":6,"score":"32.100","scoreDefault":32100},
          {"id":"driver-y","position":2,"alias":"Миша","totalPoints":4,"score":"4","scoreDefault":4}
        ]
        """.utf8)
        let details = try ActivityBoxRaceParser.details(summary(), results: participants, laps: Data("{}".utf8))
        #expect(details.lapDataUnavailable)
        #expect(details.drivers.first?.bestLap == "32.100")
        #expect(details.drivers.first?.laps == nil)
        #expect(details.drivers.last?.bestLap == nil)
        #expect(details.drivers.last?.facts.first?.value == "4")
    }

    @Test
    func protocolIdentifiesProfilesWithoutUsingParticipantIDsOrNamesakes() throws {
        let race = try JSONDecoder().decode(ActivityBoxRaceSummary.self, from: Data("""
        {"id":"race","winner":"Андрей","winnerPersonId":"winner-profile"}
        """.utf8))
        let participants = Data("""
        {"participants":[
          {"id":"winner-row","position":1,"alias":"Андрей"},
          {"id":"other-row","position":2,"alias":"Андрей","personId":63000000000000123},
          {"id":"unlinked-row","position":3,"alias":"Андрей"},
          {"id":"wrong-type-row","position":4,"alias":"Андрей","personId":{}}
        ]}
        """.utf8)

        let details = try ActivityBoxRaceParser.details(race, results: participants, laps: nil)

        #expect(details.drivers.map(\.activityBoxPersonID) == ["winner-profile", "63000000000000123", nil, nil])
    }

    @Test
    func protocolUsesAnExplicitPersonIDAndDoesNotGuessWhenFirstPlaceIsTied() throws {
        let race = try JSONDecoder().decode(ActivityBoxRaceSummary.self, from: Data("""
        {"id":"race","winner":"Андрей","winnerPersonId":"winner-profile"}
        """.utf8))
        let participants = Data("""
        [
          {"id":"first","position":1,"alias":"Андрей"},
          {"id":"second","position":1,"alias":"Андрей","personId":"explicit-profile"}
        ]
        """.utf8)

        let details = try ActivityBoxRaceParser.details(race, results: participants, laps: nil)

        #expect(details.drivers.map(\.activityBoxPersonID) == [nil, "explicit-profile"])
    }

    @Test
    func shiftedRankingNeedsIndependentDriversAtTheSameTime() throws {
        let records = try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: Data("""
        [
          {"position":1,"participant":"Alex","personId":"a","kart":"17","date":"2026-12-02T18:15:00+03:00","score":"32.100"},
          {"position":2,"participant":"Ben","personId":"b","kart":"21","date":"2026-12-02T18:15:00+03:00","score":"32.200"},
          {"position":3,"participant":"Alex","personId":"c","kart":"17","date":"2026-12-02T18:15:00+03:00","score":"32.100"}
        ]
        """.utf8))
        let alex = try #require(PilotRaceMatch.Finish(name: "Alex", position: 1, bestLap: 32100, kart: "17"))
        let ben = try #require(PilotRaceMatch.Finish(name: "Ben", position: 2, bestLap: 32200, kart: "21"))
        let slot = try #require(records.first?.recordedAt)
        for offset in [1380.0, -900.0] {
            func match(_ count: Int, _ roster: [PilotRaceMatch.Finish]) -> String? {
                let lookup = ActivityBoxRacePortraits(track: .narvskaya, startedAt: slot.addingTimeInterval(offset),
                                                      records: Array(records.prefix(count)), finishes: roster)
                return lookup.pilot(name: "Alex", kart: "17", bestLap: 32100)?.id
            }
            #expect(match(1, [alex, ben]) == nil)
            #expect(match(2, [alex, alex]) == nil)
            #expect(match(2, [alex, ben]) == "a")
            #expect(match(3, [alex, ben]) == nil)
        }
    }

    @Test
    func missingKartNeedsAnIndependentResultAndUnambiguousRanking() throws {
        let data = """
        [
          {"position":1,"participant":"Alex","personId":"a","kart":"17","date":"2026-12-02T18:15:00+03:00","score":"32.100"},
          {"position":2,"participant":"Ben","personId":"b","kart":"21","date":"2026-12-02T18:15:00+03:00","score":"32.200"},
          {"position":3,"participant":"Alex","personId":"c","kart":"23","date":"2026-12-02T18:15:00+03:00","score":"32.100"}
        ]
        """
        let start = try #require(ActivityBoxDate.parse("2026-12-02T18:37:55+03:00"))
        let alex = try #require(PilotRaceMatch.Finish(name: "Alex", position: 1, bestLap: 32100))
        let ben = try #require(PilotRaceMatch.Finish(name: "Ben", position: 2, bestLap: 32200))
        func match(_ json: String, _ roster: [PilotRaceMatch.Finish], count: Int = 2) throws -> String? {
            let records = try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: Data(json.utf8))
            let rows = Array(records.prefix(count))
            let lookup = ActivityBoxRacePortraits(track: .revo, startedAt: start, records: rows + rows, finishes: roster)
            return lookup.pilot(name: "Alex", kart: nil, bestLap: 32100)?.id
        }
        #expect(try match(data, [alex, ben]) == "a")
        #expect(try match(data, [alex]) == nil)
        #expect(try match(data, [alex, alex, ben]) == nil)
        #expect(try match(data, [alex, ben], count: 3) == nil)
        #expect(try match(data.replacingOccurrences(of: "Ben", with: "Alex"), [alex, ben]) == nil)
        #expect(try match(data.replacingOccurrences(of: "21\"", with: "17\""), [alex, ben]) == nil)
        #expect(try match(data.replacingOccurrences(of: "\"b\"", with: "\"a\""), [alex, ben]) == nil)
        var wrongKart = ben
        wrongKart.kart = "18"
        #expect(try match(data, [alex, wrongKart]) == nil)
    }

    @Test
    func portraitLookupRequiresTheSameRaceKartAndTimeAndRejectsAmbiguousIDs() throws {
        let data = Data("""
        [
          {"position":1,"participant":"Андрей","personId":"match","kart":"17","date":"2026-12-02T18:17:00+03:00","score":"32.100"},
          {"position":2,"participant":"Андрей","personId":"different-kart","kart":"21","date":"2026-12-02T18:17:00+03:00","score":"32.100"},
          {"position":3,"participant":"Андрей","personId":"old","kart":"17","date":"2026-11-02T18:17:00+03:00","score":"32.100"},
          {"position":4,"participant":"Андрей","personId":"other","kart":"17","date":"2026-12-02T18:17:00+03:00","score":"32.100"}
        ]
        """.utf8)
        let records = try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: data)
        let start = try #require(ActivityBoxDate.parse("2026-12-02T18:17:23+03:00"))
        let portraits = ActivityBoxRacePortraits(track: .premium, startedAt: start, records: Array(records.dropLast()))

        #expect(portraits.pilot(name: " андрей ", kart: "17", bestLap: 32_100)?.id == "match")
        #expect(portraits.pilot(name: "Андрей", kart: "17", bestLap: 32_101) == nil)
        #expect(portraits.pilot(name: "Андрей", kart: nil, bestLap: 32_100) == nil)
        let ambiguous = ActivityBoxRacePortraits(track: .premium, startedAt: start, records: records)
        #expect(ambiguous.pilot(name: "Андрей", kart: "17", bestLap: 32_100) == nil)
    }

    private func summary() throws -> ActivityBoxRaceSummary {
        try JSONDecoder().decode(ActivityBoxRaceSummary.self, from: Data(#"{"id":"race","name":"Финал"}"#.utf8))
    }
}

struct ActivityBoxPilotRankingTests {
    @Test
    func rankingKeepsPublicRecordWithoutProfileID() throws {
        let data = Data("""
        [
          {"position":1,"personId":null,"participant":"Пилот","kart":"17","date":"2026-12-01T22:32:00","score":"31.455"},
          {"position":3,"personId":"pilot-alex","participant":"Саша","kart":null,"date":"2026-12-02T18:17:00+03:00","score":null}
        ]
        """.utf8)
        let records = try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: data)
        #expect(records.map(\.position) == [1, 3])
        #expect(records.first?.personId == nil)
        #expect(records.first?.kart == "17")
        #expect(records.first?.lapTime == 31_455)
        #expect(records.first?.recordedAt?.formatted(ArchiveTime.archiveClock) == "22:32")
        #expect(records.last?.lapTime == nil)
    }
}

struct ActivityBoxKartRecordTests {
    @Test
    func bestPublishedLapsGroupByKartAndIgnoreMissingNumbers() throws {
        let data = Data("""
        [
          {"position":1,"kart":"5","score":"30.104"},
          {"position":2,"kart":" 5 ","score":"30.570"},
          {"position":3,"kart":"8","score":"31.000"},
          {"position":4,"kart":null,"score":"31.370"},
          {"position":5,"kart":"0","score":"31.630"},
          {"position":6,"kart":"9","score":null}
        ]
        """.utf8)
        let ranking = try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: data)
        let karts = ActivityBoxKartRecord.group(ranking)
        #expect(karts.map(\.id) == ["5", "8"])
        #expect(karts.map(\.bestLap) == [30104, 31000])
        #expect(karts.map(\.recordCount) == [2, 1])
    }
}

struct ActivityBoxPilotSearchRecordsTests {
    @Test
    func rankingRequestsIncludeBothCalendarDatesAndUTCTimes() throws {
        let start = try Date("2026-11-06T21:00:00Z", strategy: .iso8601)
        let end = try Date("2026-11-20T21:00:00Z", strategy: .iso8601)
        let query = ActivityBoxAccountClient.rankingDateParameters(start...end)
        #expect(query.map(\.name) == ["startDate", "endDate"])
        #expect(query.map(\.value) == ["2026-11-06T21:00:00.000Z", "2026-11-20T21:00:00.000Z"])
    }

    @Test
    func searchAddsRecentPilotsWithoutMergingEqualNames() throws {
        let data = Data("""
        [
          {"position":1,"personId":"a","participant":"Андрей","score":"30.500"},
          {"position":2,"personId":"a","participant":"Андрей","score":"31.000"},
          {"position":3,"personId":"b","participant":"Андрей","score":"32.000"},
          {"position":4,"personId":"158","participant":"Иван","score":"33.000"}
        ]
        """.utf8)
        let records = try JSONDecoder().decode([ActivityBoxPilotRanking].self, from: data)
        let rankings = ActivityBoxPilotSearchRecords(
            records: [.allTime: [records[0]], .fortnight: [records[1]], .quarter: [records[2], records[3]]]
        )
        let result = ActivityBoxPilotDirectory(rankings: rankings, otherRecords: [], races: [])
        let matches = result.matching("андр")
        #expect(matches.map(\.id) == ["a", "b"])
        #expect(result.matching("Андрей", includesID: false).map(\.id) == ["a", "b"])
        #expect(result.matching("158", includesID: false).isEmpty)
        #expect(result.matching("158").first?.name == "Иван")
        #expect(result.hasMissingSources)
        #expect(result.matching("Пётр").isEmpty)
        #expect(matches.first?.lapTimes.map(\.value) == ["30.500", "31.000"])
    }

    @Test
    func directoryJoinsWinnerEvidenceByIDAndKeepsPersonalTimesOutOfCompetitorProfiles() throws {
        let decoder = JSONDecoder()
        let ranks = try decoder.decode([ActivityBoxPilotRanking].self, from: Data("""
        [
          {"position":1,"personId":"AAAAAAAA-0000-0000-0000-000000000001","participant":"Саша","score":"30.500"},
          {"position":2,"personId":null,"participant":"Саша","score":"31.000"},
          {"position":3,"personId":"separate","participant":"Саша","score":"32.000"}
        ]
        """.utf8))
        let points = try decoder.decode([ActivityBoxPilotRanking].self, from: Data("""
        [{"position":1,"personId":"points","participant":"Мария","score":"20.000"}]
        """.utf8))
        let races = try ActivityBoxRaceSummary.decodeList(Data("""
        [
          {"id":"race-a","date":"2026-12-01T22:32:00","winner":"Александр",
           "winnerPersonId":"aaaaaaaa-0000-0000-0000-000000000001","finishPosition":4,"bestTimeMs":"9999"},
          {"id":"race-b","date":"2026-12-02T18:17:00+03:00","winner":"Лена","winnerPersonId":"e"},
          {"id":"race-c","winner":"Невидимый","winnerPersonId":"00000000-0000-0000-0000-000000000000"},
          {"id":"race-d","winner":"Без ID"}
        ]
        """.utf8))
        let rankings = ActivityBoxPilotSearchRecords(records: [.allTime: ranks, .fortnight: [ranks[1]]])
        let directory = ActivityBoxPilotDirectory(rankings: rankings, otherRecords: points, races: races)
        let alex = try #require(directory.matching("AAAAAAAA-0000-0000-0000-000000000001").first)
        #expect(alex.name == "Александр")
        #expect(alex.otherNames == ["Саша"])
        #expect(alex.bestLap == 30500)
        #expect(alex.victories.map(\.id) == ["race-a"])
        #expect(directory.matching("Саша").count == 2)
        #expect(directory.unidentifiedMatching("Саша").count == 1)
        #expect(directory.matching("Мария").first?.bestLap == nil)
        #expect(directory.matching("Лена").first?.portraitRecord == nil)
        #expect(directory.matching("Лена").first?.victories.map(\.id) == ["race-b"])
        #expect(directory.dataSources == [.activityBoxRanking, .activityBoxHistory])
        #expect(directory.matching("Лена").first?.dataSources == [.activityBoxHistory])
        #expect(alex.dataSources == [.activityBoxRanking, .activityBoxHistory])
        #expect(directory.matching("Невидимый").isEmpty)
        #expect(directory.pilots.count == 4)
    }
}

struct ActivityBoxPersonalProtocolTests {
    @Test
    func supplementsByRowIDWithoutMixingNamesakesOrConflictingPositions() throws {
        let summary = try JSONDecoder().decode(ActivityBoxRaceSummary.self, from: Data(#"{"id":"race"}"#.utf8))
        let session = Data("""
        [{"id":"a","alias":"Sam","position":1},{"id":"b","alias":"Ben","position":2}]
        """.utf8)
        let history = Data("""
        {"id":"race","participants":[
          {"id":"a","alias":"Sam","position":1,"personId":"11"},
          {"id":"b","alias":"Ben","position":3,"personId":"22"},
          {"id":"c","alias":"Sam","position":6,"personId":"33"},
          {"id":"x","alias":"Duplicated"},{"id":"x","alias":"Other"},{"id":"","alias":"Empty"}]}
        """.utf8)
        let roster = try ActivityBoxRaceParser.roster(in: session, history: history, raceID: "race")
        #expect(roster.map(\.name) == ["Sam", "Ben", "Sam"])
        #expect(roster.map(\.personID) == ["11", nil, "33"])
        let details = try ActivityBoxRaceParser.details(summary, results: session, laps: Data("[]".utf8), history: history)
        #expect(details.drivers.map(\.position) == ["1", "2", "6"])
        #expect(details.drivers.map(\.activityBoxPersonID) == ["11", nil, "33"])
        #expect(details.drivers.last?.lapResults.isEmpty == true)
        #expect(details.drivers.last?.bestLap == nil)
        #expect(try ActivityBoxRaceParser.roster(in: session, history: history, raceID: "other").count == 2)
        #expect(try ActivityBoxRaceParser.roster(in: session, history: Data(), raceID: "race").count == 2)
    }

    @Test
    func personalHistoryProtocolCanRecoverResultsAndIdentifyOneMatchingDriver() throws {
        let summary = try JSONDecoder().decode(ActivityBoxRaceSummary.self, from: Data("""
        {"id":"race","finishPosition":6,"bestTimeMs":"32666"}
        """.utf8))
        let data = Data("""
        {"participants":[
           {"id":"winner","alias":"Ира","position":1,"score":"32.100","scoreDefault":32100},
           {"id":"own","alias":"Андрей","position":6,"score":"32.666","scoreDefault":32666},
           {"id":"namesake","alias":"Андрей","position":7,"score":"32.666","scoreDefault":32666}
        ]}
        """.utf8)
        #expect(ActivityBoxRaceParser.hasParticipants(data))
        let details = try ActivityBoxRaceParser.details(summary, results: data, laps: nil)
        #expect(details.drivers.count == 3)
        #expect(details.lapDataUnavailable)
        let own = try #require(details.drivers.first { $0.position == "6" })
        #expect(summary.personalDriver(in: details) == own.id)
        var ambiguous = details
        ambiguous.drivers.append(own)
        #expect(summary.personalDriver(in: ambiguous) == nil)
    }
}

struct ActivityBoxExtrasTests {
    @Test func paceExcludesUntimedLapsAndIncludesHalfSecondBoundary() throws {
        let laps = [
            LapResult(id: 1, number: 1, time: 30_000),
            LapResult(id: 2, number: 2, time: 30_500),
            LapResult(id: 3, number: 3, time: 30_700),
            LapResult(id: 4, number: 4, time: 32_000),
            LapResult(id: 5, number: 5, time: 13_000, countsForRace: false),
            LapResult(id: 6, number: 6, time: 10_000, isPaceLap: false)
        ]
        let pace = try #require(RacePace(laps))
        #expect(pace.median == 30_600)
        #expect(pace.bestThree == 30_400)
        #expect(pace.nearBest == 2)
        #expect(pace.count == 4)
        #expect(RacePace([laps[0]]) == nil)
    }

    @Test func historyCountsOnlyClassifiedResultsForPositions() throws {
        let races = try ActivityBoxRaceSummary.decodeList(Data("""
        [{"id":"a","finishPosition":3,"bestTimeMs":"32000","date":"2026-03-01T22:00:00Z"},
         {"id":"b","finishPosition":1,"bestTimeMs":"31000","date":"2026-03-02T03:00:00Z"},
         {"id":"c","finishPosition":0}]
        """.utf8))
        let stats = PersonalRaceStats(races)
        #expect(stats.dates.count == 1)
        #expect(stats.podiums == 2)
        #expect(stats.wins == 1)
        #expect(stats.average == 2)
        #expect(stats.best == 31_000)
    }

    @Test func openingHoursUseTheAppLanguageWithoutAssumingDayOrder() throws {
        let hours = try JSONDecoder().decode(ClubDashboardItem.Schedule.self, from: Data("""
        {"closed":"Выходной","days":[
          {"day":"ВОСКРЕСЕНЬЕ","isCurrent":true},{"day":" Пн. ","value":"12:00–23:00"},
          {"day":"Fri","value":"Closed"},{"day":"Wednesday"},{"day":"31.12","value":"10:00–16:00"}]}
        """.utf8))
        let days = hours.days
        #expect(days.map { $0.weekdayName(in: Locale(identifier: "en_US")) } == ["Sunday", "Monday", "Friday", "Wednesday", "31.12"])
        #expect(days.map { $0.weekdayName(in: Locale(identifier: "ru_RU")) } == ["Воскресенье", "Понедельник", "Пятница", "Среда", "31.12"])
        #expect(days[0].displayHours(closed: hours.closed) == String(localized: "Закрыто"))
        #expect(days[1].displayHours(closed: hours.closed) == "12:00–23:00")
        #expect(days[2].displayHours(closed: nil) == String(localized: "Закрыто"))
        #expect(days[3].displayHours(closed: nil) == "—")
    }

    @Test func dashboardIgnoresUnrelatedWidgets() throws {
        let items = try JSONDecoder().decode([ClubDashboardItem].self, from: Data("""
        [{"kind":17,"data":"other"},{"kind":3,"data":{"days":[{"day":"Monday","value":"12:00 - 23:00"}]}}]
        """.utf8))
        #expect(items.compactMap(\.schedule).first?.days.first?.value == "12:00 - 23:00")
        #expect(try JSONDecoder().decode([ClubMessage].self, from: Data("[]".utf8)).isEmpty)
    }
}

struct ClubHistoryTests {
    @Test func winnersStaySeparateWhenNamesMatch() throws {
        let races = try ActivityBoxRaceSummary.decodeList(Data("""
        [{"id":"a","winner":"Sam","winnerPersonId":"1"},
         {"id":"b","winner":"Sam","winnerPersonId":"2"},
         {"id":"c","winner":"Sam","winnerPersonId":"2"},
         {"id":"d","winner":"Sam"},
         {"id":"e","winner":"Sam","winnerPersonId":"0"}]
        """.utf8))
        let winners = PersonalRaceStats.winners(in: races)
        #expect(winners.map(\.id) == ["2", "1"])
        #expect(winners.map { $0.victories.count } == [2, 1])
    }

    @Test func orderPreservesSeparateReceiptsAndFractionalDate() throws {
        let data = Data("""
        [{"orderDate":"2026-03-12T19:30:12.1234","displayName":"Test",
          "bills":[{"id":"one","number":"001"},{"id":"two","number":"002"}]}]
        """.utf8)
        let order = try #require(JSONDecoder().decode([ClubOrder].self, from: data).first)
        #expect(order.date != nil)
        #expect(order.bills?.map(\.id) == ["one", "two"])
    }
}

extension ActivityBoxVenueRoutingTests {
    private actor EditorTransport: HTTPTransport {
        var writes: [URLRequest] = []

        func data(for request: URLRequest, retry: Bool) async throws -> Data {
            if request.url?.path == "/api/features/version/premium" {
                return Data("""
                {"version":"1","features":[
                  {"name":"person","actions":[
                    {"name":"setProfile","method":"POST","url":"api/person/setProfile/{clientKey}"},
                    {"name":"setPicture","method":"POST","url":"api/person/setPicture/{clientKey}"},
                    {"name":"hasValidMembershipsV2","method":"GET","url":"api/person/status/{clientKey}"}]},
                  {"name":"orders","actions":[
                    {"name":"listV2","method":"GET","url":"api/orders/list/{clientKey}"},
                    {"name":"downloadReceipt","method":"POST","url":"api/orders/download/{clientKey}"}]}]}
                """.utf8)
            }
            if request.httpMethod == "GET" {
                return Data(#"{"personId":"1","allowEdit":true,"firstName":"Sam","name":"Lee","alias":"Kart"}"#.utf8)
            }
            #expect(!retry)
            writes.append(request)
            return Data()
        }
    }

    @Test func profileEditsUseAuthenticatedOwnerAndRefreshOldRoutes() async throws {
        let session = ActivityBoxSession(host: "mobile-api8.sms-timing.com", venue: "premium", accessToken: "fixture",
                                         version: "fixture", routes: ["person.profileV2": .init(method: "GET", url: "api/profile/{clientKey}")],
                                         deviceToken: "fixture")
        let storage = ReadOnlySessionStorage(sessions: [.premium: try JSONEncoder().encode(session)])
        let transport = EditorTransport()
        let routes = try await ActivityBoxBootstrap(http: transport).refreshRoutes(for: session)
        #expect(routes.routes["orders.listV2"] != nil)
        #expect(routes.routes["orders.downloadReceipt"] != nil)
        #expect(routes.routes["person.hasValidMembershipsV2"] != nil)
        let client = ActivityBoxAccountClient(http: transport, keychain: storage, profileCache: storage)
        let profile = try JSONDecoder().decode(ActivityBoxProfile.self, from: Data(
            #"{"personId":"1","firstName":"Sam","name":"Lee","alias":"Kart","allowEdit":true}"#.utf8
        ))
        var form = ActivityBoxProfileFields(profile)
        form.alias = "  Driver "
        await #expect(throws: ActivityBoxAccountError.self) {
            try await client.updateProfile(.fields(form), owner: "2", on: .premium)
        }
        try await client.updateProfile(.fields(form), owner: "1", on: .premium)
        let photo = Data([255, 216, 255, 217])
        try await client.updateProfile(.photo(photo), owner: "1", on: .premium)
        let writes = await transport.writes
        try #require(writes.count == 2)
        #expect(writes[0].url?.path == "/api/person/setProfile/premium")
        let fields = try JSONDecoder().decode([String: String].self, from: #require(writes[0].httpBody))
        #expect(fields == ["firstName": "Sam", "name": "Lee", "alias": "Driver"])
        #expect(writes[1].url?.path == "/api/person/setPicture/premium")
        #expect(writes[1].value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
        #expect(writes[1].httpBody == photo)
        #expect(await client.racingPortrait(personID: "1", on: .premium) == photo)
    }

    @MainActor @Test func avatarCropTracksZoomAndPanInImagePixels() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 600), format: format).image { _ in }
        let crop = ProfileCrop(image: try #require(image.cgImage))
        let view = PhotoCropView.CropScrollView(crop: crop)
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        view.layoutIfNeeded()
        #expect(view.minimumZoomScale == 0.5)
        #expect(view.contentOffset.x == 50)
        view.zoomScale = 1
        view.contentOffset = CGPoint(x: 120, y: 180)
        #expect(crop.rect == CGRect(x: 120, y: 180, width: 300, height: 300))
        view.zoomScale = view.minimumZoomScale
        view.contentOffset = .zero
        #expect(crop.rect == CGRect(x: 0, y: 0, width: 600, height: 600))
    }

    @MainActor @Test func avatarIsSquareJPEGAndRejectsUnreadableInput() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 720, height: 840)).image { _ in }
        let bytes = try #require(image.pngData())
        let jpeg = try #require(await ActivityBoxProfileEditor.squarePhoto(bytes))
        #expect(jpeg.starts(with: [255, 216, 255]))
        let result = try #require(UIImage(data: jpeg))
        #expect(result.size == CGSize(width: 640, height: 640))
        #expect(await ActivityBoxProfileEditor.squarePhoto(Data()) == nil)
    }
}

@MainActor
struct PilotResultIndexTests {
    private func ranking(_ id: String) throws -> ActivityBoxPilotRanking {
        let json = """
        {"position":1,"participant":"Racer","personId":"\(id)","kart":"7","date":"2026-12-02T18:17:00+03:00","score":"32.100"}
        """
        return try JSONDecoder().decode(ActivityBoxPilotRanking.self, from: Data(json.utf8))
    }

    @Test(arguments: [true, false])
    func learnsAcrossLaunchesAndRespectsUnlink(rankingFirst: Bool) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = URL.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let row = try ranking("123")
        let ref = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 8))
        let result = try #require(PilotResultIndex.Result(name: "racer", date: row.recordedAt, kart: "7", lap: 32100, reference: ref))
        let first = PilotLibrary(defaults: defaults, cacheDirectory: directory)
        first.setActivityBoxSession(true, on: .premium)
        first.indexResults(on: .premium, archive: rankingFirst ? [] : [result], rankings: rankingFirst ? [row] : [])
        #expect(first.activityBoxPilot(for: ref) == nil)
        let second = PilotLibrary(defaults: defaults, cacheDirectory: directory)
        second.setActivityBoxSession(true, on: .premium)
        second.indexResults(on: .premium, archive: rankingFirst ? [result] : [], rankings: rankingFirst ? [] : [row])
        let linked = try #require(PilotLibrary(defaults: defaults, cacheDirectory: directory).activityBoxPilot(for: ref))
        #expect(linked.id == "123")
        #expect(second.linkedArchivePilots(on: .premium, matching: "123").map(\.reference) == [ref])
        second.unlink(linked)
        let third = PilotLibrary(defaults: defaults, cacheDirectory: directory)
        third.setActivityBoxSession(true, on: .premium)
        let another = try #require(PilotResultIndex.Result(name: "Other", date: row.recordedAt, kart: "9", lap: 32500, reference: ref))
        third.indexResults(on: .premium, archive: [another])
        #expect(third.activityBoxPilot(for: ref) == nil)
    }

    @Test func rejectsConflictingEvidenceAndUnrelatedResults() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = PilotLibrary(defaults: defaults)
        library.setActivityBoxSession(true, on: .premium)
        library.setActivityBoxSession(true, on: .narvskaya)
        let row = try ranking("123")
        let date = try #require(row.recordedAt)
        let ref = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 8))
        let other = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 9))
        let result = try #require(PilotResultIndex.Result(name: "Racer", date: date, kart: "7", lap: 32100, reference: ref))
        library.indexResults(on: .narvskaya, rankings: [row])
        library.indexResults(on: .premium, archive: [result])
        #expect(library.activityBoxPilot(for: ref) == nil)
        library.indexResults(on: .premium, rankings: [row, try ranking("456")])
        #expect(library.activityBoxPilot(for: ref) == nil)
        let box = ActivityBoxFavoritePilot(track: .premium, id: "123", name: "Racer")
        library.rememberConfirmed([ref, other].map { PilotLink(archive: Pilot(reference: $0, name: "Racer"), activityBox: box) }, on: .premium)
        #expect(library.archivePilot(for: box) == nil)
        var index = PilotResultIndex()
        let mismatches = [
            PilotResultIndex.Result(name: "Racer", date: date, kart: "8", lap: 32100, reference: ref),
            PilotResultIndex.Result(name: "Racer", date: date, kart: "7", lap: 32101, reference: ref),
            PilotResultIndex.Result(name: "Racer", date: date.addingTimeInterval(600), kart: "7", lap: 32100, reference: ref)
        ].compactMap { $0 }
        let added = index.add(mismatches, records: [row], on: .premium)
        #expect(added)
        #expect(index.candidates(on: .premium).isEmpty)
        let changed = index.add(mismatches, records: [row], on: .premium)
        #expect(!changed)
    }
}

struct RelatedPilotHistoryTests {
    @Test func prioritizesWinsWithoutRepeatingTheCurrentRaceOrUnrelatedDays() throws {
        let races = try JSONDecoder().decode([ActivityBoxRaceSummary].self, from: Data("""
        [
          {"id":"current","date":"2026-12-01T10:00:00+03:00","winner":"Racer","winnerPersonId":"1"},
          {"id":"other","date":"2026-11-01T10:00:00+03:00","winner":"Someone","winnerPersonId":"2"},
          {"id":"near","date":"2026-12-01T10:30:00+03:00"},
          {"id":"near","date":"2026-12-01T10:30:00+03:00"},
          {"id":"win","date":"2026-11-01T10:30:00+03:00","winner":"RACER","winnerPersonId":"1"},
          {"id":"old","date":"2026-11-01T10:40:00+03:00","winner":"Racer"}
        ]
        """.utf8))
        let ref = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 8))
        let target = Pilot(reference: ref, name: "Driver", nickname: "Racer")
        let start = try #require(races.first?.startedAt)
        let selected = PilotLookup(track: .premium, start: start, scope: .publicRace).relatedRaces(races, targets: [target], excluding: "current")
        #expect(selected.map(\.id) == ["win", "near"])
    }

    @Test func requiresSamePublicDriverAndRejectsConflictingRankings() throws {
        let ref = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 8))
        let other = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 9))
        let pilot = Pilot(reference: ref, name: "Racer")
        let row = try JSONDecoder().decode(ActivityBoxPilotRanking.self, from: Data("""
        {"position":1,"participant":"Racer","personId":"123","kart":"7","date":"2026-12-02T18:17:00+03:00","score":"32.100"}
        """.utf8))
        let date = try #require(row.recordedAt)
        func evidence(_ rows: [ActivityBoxPilotRanking]) -> RacePilotEvidence {
            let portraits = ActivityBoxRacePortraits(track: .premium, startedAt: date, records: rows)
            return RacePilotEvidence(pilots: [1: pilot], karts: [1: "7"], records: rows, portraits: portraits,
                                     archiveFailed: false, rankingFailed: false, lapMatches: 0)
        }
        var driver = DriverResult(id: 1, position: "1", name: "Racer", kart: nil, laps: 10, bestLap: "32.100")
        driver.activityBoxPersonID = "456"
        #expect(evidence([]).verifiedLinks(in: [driver], for: [other]).isEmpty)
        #expect(evidence([]).verifiedLinks(in: [driver], for: [ref]).first?.activityBox.id == "456")
        #expect(evidence([row]).verifiedLinks(in: [driver], for: [ref]).isEmpty)
        driver.activityBoxPersonID = nil
        #expect(evidence([row]).verifiedLinks(in: [driver], for: [ref]).first?.activityBox.id == "123")
        #expect(evidence([]).verifiedLinks(in: [driver], for: [ref]).isEmpty)
    }
}

struct PilotCalendarTests {
    private func record(id: String) throws -> ActivityBoxPilotRanking {
        try JSONDecoder().decode(ActivityBoxPilotRanking.self, from: Data("""
        {"position":1,"participant":"Racer","personId":"\(id)","kart":"7","date":"2026-12-02T18:17:00+03:00","score":"32.100"}
        """.utf8))
    }

    private actor ProtocolTransport: HTTPTransport {
        let status: Int?
        var calls = 0

        init(status: Int?) { self.status = status }

        func data(for request: URLRequest, retry: Bool) async throws -> Data {
            calls += 1
            if let status { throw HTTPResponseError(status: status) }
            guard request.value(forHTTPHeaderField: "Accept") == "application/json" else {
                return Data("<html></html>".utf8)
            }
            return Data(#"{"id":42,"drivers":[{"id":9,"name":"A","position":1,"laps":[]}]}"#.utf8)
        }
    }

    @Test func archiveChangesFormatOnlyForMissingRepresentations() async throws {
        for status in [401, 403, 429, 503] {
            let transport = ProtocolTransport(status: status)
            let archive = TimingArchive(http: transport)
            await #expect(throws: HTTPResponseError.self) {
                try await archive.results(track: .premium, heatID: 42)
            }
            #expect(await transport.calls == 1)
        }
        let transport = ProtocolTransport(status: nil)
        let details = try await TimingArchive(http: transport).results(track: .premium, heatID: 42)
        #expect(details.drivers.first?.profile?.id == 9)
        #expect(await transport.calls == 2)
    }

    private actor LimitedArchive: HTTPTransport {
        var count = 0

        func data(for request: URLRequest, retry: Bool) async throws -> Data {
            count += 1
            if count == 1 { return Data("profile".utf8) }
            throw HTTPResponseError(status: 429)
        }
    }

    @Test func calendarAndProfileShareRateLimitAndCachedPages() async throws {
        let upstream = LimitedArchive()
        let transport = PublicArchiveTransport(upstream: upstream)
        let profile = TimingArchiveParser.baseURL.appending(path: "premium/drivers/1")
        let page = TimingArchiveParser.historyURL(for: .premium, before: 123)
        let initial = try await transport.html(at: profile)
        #expect(initial == "profile")
        for _ in 0..<2 {
            do {
                _ = try await transport.html(at: page)
                Issue.record("Expected rate limiting")
            } catch let error as HTTPResponseError {
                #expect(error.status == 429)
            }
        }
        let cached = try await transport.html(at: profile)
        #expect(cached == initial)
        #expect(await upstream.count == 2)
    }

    @Test func historicalRankingsExpireAndStayWithinOneAccountAndTrack() throws {
        let start = try #require(ActivityBoxDate.parse("2026-12-02T18:17:00+03:00"))
        let now = start.addingTimeInterval(7200)
        let account = UUID()
        func key(_ track: RaceTrack, _ owner: UUID) -> HistoricalRankingCache.Key {
            .init(track: track, authorization: owner, query: [], dates: start...start.addingTimeInterval(900))
        }
        let rows = [try record(id: "123")]
        var cache = HistoricalRankingCache()
        let request = key(.premium, account)
        cache.save(rows, for: request, now: start)
        #expect(cache.records(for: request, now: start) == nil)
        cache.save(rows, for: request, now: now)
        #expect(cache.records(for: request, now: now) == rows)
        #expect(cache.records(for: key(.premium, UUID()), now: now) == nil)
        #expect(cache.records(for: key(.revo, account), now: now) == nil)
        #expect(cache.records(for: request, now: now.addingTimeInterval(300)) == nil)
    }

    @Test func scheduledResultMustAlsoMatchThePublishedProtocol() throws {
        let row = try record(id: "123")
        let start = try #require(row.recordedAt).addingTimeInterval(1200)
        let ref = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 8))
        let pilot = Pilot(reference: ref, name: "Racer")
        var driver = DriverResult(id: 1, position: "2", name: "Racer", kart: "7", laps: 10, bestLap: "32.100")
        driver.profile = ref
        var heat = HeatDetails(startedAt: start, drivers: [driver])
        let lookup = PilotLookup(track: .premium, start: start, scope: .profile)
        #expect(lookup.links(for: [pilot], heats: [heat], records: [row]).count == 1)
        heat.startedAt = start.addingTimeInterval(3600)
        #expect(lookup.links(for: [pilot], heats: [heat], records: [row]).isEmpty)
        heat.startedAt = start
        driver.profile = TimingProfileReference(track: .narvskaya, kind: .driver, id: 8)
        heat.drivers.append(driver)
        #expect(lookup.links(for: [pilot], heats: [heat], records: [row]).isEmpty)
        heat.drivers = [driver]
        #expect(lookup.links(for: [pilot], heats: [heat], records: [row]).isEmpty)
    }

    @Test func calendarUsesUnlistedDaysAndLeavesTheCurrentVisitUntilLast() throws {
        let start = try #require(ActivityBoxDate.parse("2026-12-02T18:17:00+03:00"))
        let day = try #require(ArchiveTime.day(containing: start)?.lowerBound)
        let previous = day.addingTimeInterval(-86_400)
        let listed = day.addingTimeInterval(-172_800)
        let heat = HeatSummary(id: 1, name: "Heat", date: "", time: "", driverCount: nil)
        let row = TimingProfileResult(id: 1, heat: heat, lapTime: 32100, date: listed, when: "", counterpart: nil, counterpartName: nil)
        let profile = TimingProfile(name: "Racer", lapCount: nil, heatCount: 6, results: [row],
                                    activityDays: [day, previous, listed, previous])
        #expect(PilotLookup.unlistedDays(in: profile, excluding: start) == [previous, day])
    }

    @Test func gridSearchSharesDaysAndSkipsUnneededOlderDates() throws {
        let start = try #require(ActivityBoxDate.parse("2026-12-02T18:17:00+03:00"))
        let today = try #require(ArchiveTime.day(containing: start)?.lowerBound)
        let first = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 8))
        let second = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 9))
        let third = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 10))
        func day(_ offset: Int) -> Date { today.addingTimeInterval(-86_400 * Double(offset)) }
        func profile(_ days: [Int]) -> TimingProfile {
            TimingProfile(name: "Same", lapCount: nil, heatCount: nil, results: [], activityDays: days.map(day))
        }
        let plan = PilotLookup(track: .premium, start: start, scope: .publicRace).calendar([
            first: profile([0, 1, 2, 3]), second: profile([2, 2]), third: profile([4, 5])
        ])
        #expect(plan.map { $0.0 } == [day(2), day(1), day(4)])
        #expect(plan.first?.1 == [first, second])
        #expect(plan.last?.1 == [third])
    }

    private actor ProtocolLog: RaceArchive {
        let circuit: DemoCircuit
        let only: Int
        private(set) var reads: [Int] = []

        init(_ circuit: DemoCircuit, only heat: Int) {
            self.circuit = circuit
            only = heat
        }

        func results(track: RaceTrack, heat: HeatSummary) async throws -> HeatDetails {
            try await HTTPRequestBudget.current?.consume()
            reads.append(heat.id)
            guard heat.id == only else { throw URLError(.notConnectedToInternet) }
            return try circuit.results(track: track, heat: heat)
        }

        func history(track: RaceTrack, before cursor: Int?) -> ArchivePage { ArchivePage(days: []) }
        func publicHistory(track: RaceTrack, before cursor: Int?) -> ArchivePage { ArchivePage(days: []) }
        func startTime(track: RaceTrack, heatID: Int) -> Date? { nil }
        func pilotSearchPage(track: RaceTrack, before cursor: Int?) -> (ArchivePage, [Pilot]) { (ArchivePage(days: []), []) }
        func protocolPilots(track: RaceTrack, heatID: Int) -> [Pilot] { [] }
    }

    @Test func profileChecksItsOnlyAvailableHeatAndHonorsCancellationAndReadLimits() async throws {
        let circuit = DemoCircuit(now: Date(timeIntervalSince1970: 1_800_000_000))
        let account = DemoAccount(circuit: circuit)
        let race = circuit.races[0]
        let pilots = [circuit.pilots[0]]
        let log = ProtocolLog(circuit, only: race.heat.id)
        let resolver = PilotArchiveLinkResolver(archive: log, accounts: account, catalog: circuit)
        let records = await account.publishedPilotRecords(on: .premium, during: [race.start...race.start], raceID: nil)
        let plan = PilotLookup(track: .premium, start: race.start, scope: .profile)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await resolver.search(plan, pilots: pilots, records: records)
        }
        #expect(await cancelled.value.isEmpty)
        let otherClub = PilotLookup(track: .revo, start: race.start, scope: .profile)
        #expect(await resolver.search(otherClub, pilots: pilots, records: records).isEmpty)
        let exhausted = await HTTPRequestBudget.$current.withValue(HTTPRequestBudget(limit: 0)) {
            await resolver.search(plan, pilots: pilots, records: records)
        }
        #expect(exhausted.isEmpty)
        #expect(await log.reads.isEmpty)
        let matched = await resolver.search(plan, pilots: pilots, records: records)
        #expect(matched.map(\.activityBox.id) == ["1"])
        #expect(await log.reads == [race.heat.id])
    }

    @Test func historicalLookupConfirmsSharedProtocolOnPublicAndPersonalScreens() async throws {
        let circuit = DemoCircuit(now: Date(timeIntervalSince1970: 1_800_000_000))
        let account = DemoAccount(circuit: circuit)
        let pilots = Array(circuit.pilots.prefix(2))
        let previous = circuit.races[1].start
        let records = await account.publishedPilotRecords(on: .premium, during: [previous...previous], raceID: nil)
        for scope in [PilotLookup.Scope.publicRace, .personalRace] {
            let log = ProtocolLog(circuit, only: circuit.races[1].heat.id)
            let resolver = PilotArchiveLinkResolver(archive: log, accounts: account, catalog: circuit)
            let plan = PilotLookup(track: .premium, start: circuit.races[0].start, scope: scope)
            let links = await resolver.search(plan, pilots: pilots, records: records)
            #expect(links.map(\.archive.reference) == pilots.map(\.reference))
            #expect(links.map(\.activityBox.id) == ["1", "2"])
            #expect(await log.reads == [circuit.races[1].heat.id])
        }
    }

    @Test func historicalProofRequiresOneHeatAndUnambiguousID() throws {
        let row = try record(id: "123")
        let ref = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 8))
        let pilot = Pilot(reference: ref, name: "New alias")
        var driver = DriverResult(id: 1, position: "2", name: "Racer", kart: "7", laps: 10, bestLap: "32.100")
        driver.profile = ref
        let heat = HeatDetails(startedAt: row.recordedAt, drivers: [driver])
        let lookup = PilotLookup(track: .premium, start: nil, scope: .profile)
        let conflicting = try record(id: "456")
        let missing = try record(id: "0")
        #expect(lookup.links(for: [pilot], heats: [heat], records: [row, row]).map(\.activityBox.id) == ["123"])
        #expect(lookup.links(for: [pilot], heats: [heat, heat], records: [row]).isEmpty)
        #expect(lookup.links(for: [pilot], heats: [heat], records: [row, conflicting]).isEmpty)
        #expect(lookup.links(for: [pilot], heats: [heat], records: [missing, row]).isEmpty)
        #expect(lookup.links(for: [pilot], heats: [heat], records: [missing]).isEmpty)
    }

    @Test func rejectsMultipleHeatsAndInconsistentIDs() throws {
        let row = try record(id: "123")
        let start = try #require(row.recordedAt).addingTimeInterval(600)
        let kart = try #require(TimingProfileReference(track: .premium, kind: .kart, id: 7))
        func result(_ id: Int) -> TimingProfileResult {
            let heat = HeatSummary(id: id, name: "Heat", date: "", time: "", driverCount: nil)
            return TimingProfileResult(id: id, heat: heat, lapTime: 32100, date: start, when: "", counterpart: kart, counterpartName: "7")
        }
        let other = try record(id: "456")
        let missing = try record(id: "0")
        #expect(PilotLookup.calendarMatches([row, row], results: [result(1)])[1]?.pilotID == "123")
        #expect(PilotLookup.calendarMatches([row], results: [result(1), result(2)]).isEmpty)
        #expect(PilotLookup.calendarMatches([row, other], results: [result(1)]).isEmpty)
        #expect(PilotLookup.calendarMatches([row, missing], results: [result(1)]).isEmpty)
        #expect(PilotLookup.calendarMatches([missing], results: [result(1)]).isEmpty)
    }
}

@MainActor
struct PilotIndexScheduleTests {
    @Test func rotationPersistsAcrossSkippedDaysAndRetries() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date.now
        var plans: [PilotIndexPlan] = []
        for day in [0, 3, 5, 6, 8] {
            let schedule = PilotIndexSchedule(defaults: defaults)
            await schedule.run(on: .revo, now: start.addingTimeInterval(Double(day * 86_400))) { _, plan in
                plans.append(plan)
                return day == 3 ? nil : []
            }
        }
        #expect(plans == [.weeklyPoints, .shortPeriods, .shortPeriods, .weeklyLaps, .weeklyPoints])
    }

    @Test func dailyRefreshSurvivesRelaunchAndIsScopedToVenue() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date.now
        let schedule = PilotIndexSchedule(defaults: defaults)
        var calls = 0
        await schedule.run(on: .premium, now: start) { processed, plan in
            #expect(plan == .weeklyPoints)
            #expect(processed.isEmpty)
            calls += 1
            await schedule.run(on: .premium, now: start) { _, _ in
                Issue.record("Concurrent refresh")
                return []
            }
            return ["a"]
        }
        let restored = PilotIndexSchedule(defaults: defaults)
        await restored.run(on: .premium, now: start.addingTimeInterval(86_399)) { _, _ in
            Issue.record("Refreshed too early")
            return []
        }
        await restored.run(on: .narvskaya, now: start) { processed, plan in
            #expect(plan == .weeklyPoints)
            #expect(processed.isEmpty)
            calls += 1
            return ["b"]
        }
        await restored.run(on: .premium, now: start.addingTimeInterval(86_400)) { processed, plan in
            #expect(plan == .shortPeriods)
            #expect(processed == ["a"])
            calls += 1
            return []
        }
        await restored.run(on: .drive) { _, _ in
            Issue.record("Unsupported track")
            return []
        }
        #expect(calls == 3)
    }

    @Test func interruptedRefreshRetainsOnlyUnusedRequests() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date.now
        let schedule = PilotIndexSchedule(defaults: defaults)
        await schedule.run(on: .premium, now: start) { _, _ in
            try? await HTTPRequestBudget.current?.consume()
            return nil
        }
        #expect(HTTPRequestBudget.current == nil)
        await schedule.run(on: .premium, now: start.addingTimeInterval(60)) { _, _ in
            Issue.record("Retried too early")
            return []
        }
        var allowed = 0
        await PilotIndexSchedule(defaults: defaults).run(on: .premium, now: start.addingTimeInterval(900)) { _, _ in
            allowed = await withTaskGroup(of: Int.self) { group in
                for _ in 0..<45 {
                    group.addTask {
                        guard let budget = HTTPRequestBudget.current else { return 0 }
                        do { try await budget.consume(); return 1 } catch { return 0 }
                    }
                }
                var total = 0
                for await count in group { total += count }
                return total
            }
            return nil
        }
        #expect(allowed == 35)
        await schedule.run(on: .premium, now: start.addingTimeInterval(3600)) { _, _ in
            Issue.record("Budget exhausted")
            return []
        }
    }

    @Test func selectsTwoNewestUnseenDistinctRaces() throws {
        let races = try JSONDecoder().decode([ActivityBoxRaceSummary].self, from: Data("""
        [
          {"id":"a","date":"2026-12-01T10:00:00+03:00"},
          {"id":"b","date":"2026-12-02T10:00:00+03:00"},
          {"id":"c","date":"2026-12-03T10:00:00+03:00"},
          {"id":"d","date":"2026-12-04T10:00:00+03:00"},
          {"id":"d","date":"2026-12-04T10:00:00+03:00"},
          {"id":"e"}
        ]
        """.utf8))
        #expect(AppServices.indexRaces(races, excluding: ["c"]).map(\.id) == ["d", "b"])
    }
}

@MainActor
struct PilotCacheTests {
    private func pair(_ id: Int, name: String = "Racer") throws -> PilotLink {
        let ref = try #require(TimingProfileReference(track: .premium, kind: .driver, id: id))
        return PilotLink(archive: Pilot(reference: ref, name: name),
                         activityBox: ActivityBoxFavoritePilot(track: .premium, id: String(id), name: name))
    }

    @Test func boundsBothFilesAndKeepsRecentEntries() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = PilotIndexCache(directory: dir)
        let longName = String(repeating: "Я", count: 200)
        var links = try (1...700).map { try pair($0, name: longName) }
        let rows = links.map { pair in
            PilotResultIndex.Result(name: longName, date: Date(timeIntervalSince1970: Double(pair.archive.id.id)),
                                    kart: "5", lap: 31234, reference: pair.archive.reference)!
        }
        var index = PilotResultIndex()
        _ = index.add(rows + rows.map { row in
            PilotResultIndex.Result(name: longName, date: row.date, kart: "6", lap: 31235, reference: row.reference)!
        }, records: [], on: .premium)
        let saved = cache.saveIndex(&index, on: .premium)
        #expect(saved)
        let restored = try #require(cache.loadIndex(on: .premium))
        #expect(try JSONEncoder().encode(restored).count <= PilotIndexCache.resultLimit)
        cache.saveLinks(&links, on: .premium)
        let cached = cache.loadLinks(on: .premium)
        #expect(try JSONEncoder().encode(cached).count <= PilotIndexCache.linkLimit)
        #expect(cached.count < 512)
        #expect(cached.last?.activityBox.id == "700")
    }

    @Test func clearingCacheKeepsManualAndFavoriteLinks() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dir = URL.temporaryDirectory.appending(path: suite)
        let library = PilotLibrary(defaults: defaults, cacheDirectory: dir)
        library.setActivityBoxSession(true, on: .premium)
        let manual = try pair(1)
        let favorite = try pair(2)
        let automatic = try pair(3)
        library.link(manual.archive, with: manual.activityBox)
        library.rememberConfirmed([favorite, automatic], on: .premium)
        library.toggleFavorite(favorite.archive)
        try FileManager.default.removeItem(at: dir)
        let restored = PilotLibrary(defaults: defaults, cacheDirectory: dir)
        #expect(restored.activityBoxPilot(for: manual.archive.reference) == manual.activityBox)
        #expect(restored.activityBoxPilot(for: favorite.archive.reference) == favorite.activityBox)
        #expect(restored.isFavorite(favorite.activityBox))
        #expect(restored.activityBoxPilot(for: automatic.archive.reference) == nil)
    }

    @Test func failedWriteStillAllowsInMemoryMatching() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let blocked = URL.temporaryDirectory.appending(path: suite)
        try Data().write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }
        let library = PilotLibrary(defaults: defaults, cacheDirectory: blocked)
        library.setActivityBoxSession(true, on: .premium)
        let candidate = try pair(7)
        let row = try JSONDecoder().decode(ActivityBoxPilotRanking.self, from: Data("""
        {"position":1,"participant":"Racer","personId":"7","kart":"7","date":"2026-12-02T18:17:00+03:00","score":"32.100"}
        """.utf8))
        let result = try #require(PilotResultIndex.Result(name: "Racer", date: row.recordedAt, kart: "7", lap: 32100,
                                                          reference: candidate.archive.reference))
        library.indexResults(on: .premium, rankings: [row])
        library.indexResults(on: .premium, archive: [result])
        #expect(library.activityBoxPilot(for: candidate.archive.reference) == candidate.activityBox)
        #expect(try Data(contentsOf: blocked).isEmpty)
    }
}

struct PilotHistoryTests {
    private func heat(_ id: Int) -> HeatSummary {
        HeatSummary(id: id, name: "Heat", date: "02.12.2026", time: "18:17", driverCount: 2)
    }

    private func race() throws -> ActivityBoxRaceSummary {
        let json = #"{"id":"race","date":"2026-12-02T18:17:12+03:00","bestTimeMs":"29999"}"#
        return try JSONDecoder().decode(ActivityBoxRaceSummary.self, from: Data(json.utf8))
    }

    @Test func partialDayExpandsWithoutDuplicatingResults() throws {
        let race = try race()
        let date = try #require(race.startedAt)
        let rows = [33_000, 32_000, 34_000].map {
            TimingProfileResult(id: $0, heat: heat(1), lapTime: $0, date: date, when: "", counterpart: nil, counterpartName: nil)
        }
        let profile = TimingProfile(name: "A", lapCount: nil, heatCount: 2, results: rows, activityDays: [date, date])
        var history = PilotHistory(profile: profile)
        #expect(history.pendingDays == [date])
        let combined = history.entries(victories: [race], appearances: [race])
        #expect(combined.count == 1)
        #expect(combined.first?.victory == true)
        #expect(combined.first?.point?.milliseconds == 32_000)
        history.add([heat(1), heat(2), heat(2)], on: date)
        #expect(history.archive.count == 2)
        #expect(history.pendingDays.isEmpty)
        #expect(Array(history.pendingHeats.keys) == [2])
        let ambiguous = history.entries(victories: [race], appearances: [race])
        #expect(ambiguous.count == 3)
        #expect(ambiguous.first { $0.race != nil }?.bestLap == nil)
    }

    @Test func onlyUniqueDriverOnSameTrackAddsPoint() throws {
        let ref = try #require(TimingProfileReference(track: .premium, kind: .driver, id: 8))
        var driver = DriverResult(id: 1, position: "2", name: "A", kart: "7", laps: 10, bestLap: "32.100")
        driver.profile = ref
        var other = DriverResult(id: 2, position: "1", name: "A", kart: "6", laps: 10, bestLap: "31.100")
        other.profile = TimingProfileReference(track: .narvskaya, kind: .driver, id: 8)
        var history = PilotHistory()
        history.add([heat(1), heat(2), heat(3)], on: Date())
        history.apply(HeatDetails(drivers: [driver, other]), heatID: 1, driver: ref)
        history.apply(HeatDetails(drivers: [other]), heatID: 2, driver: ref)
        history.apply(HeatDetails(drivers: [driver, driver]), heatID: 3, driver: ref)
        #expect(!history.hasMore)
        #expect(history.archive[1]?.point?.milliseconds == 32_100)
        #expect(history.archive[2]?.point == nil)
        #expect(history.archive[3]?.point == nil)
    }
}

struct PrimoPortraitTests {
    @Test func searchRequiresOneExactLinkedResult() {
        typealias Page = PrimoBestTimesClient.Page
        let first = Page.Row(rank: 1, name: "Racer", time: "28.100", kart: nil, linkedMemberID: "12")
        let other = Page.Row(rank: 2, name: "RACER", time: "29.200", kart: nil, linkedMemberID: "23")
        func match(_ rows: [Page.Row], found: Bool = true) -> String? {
            Page(rows: rows, total: rows.count, nextStart: nil, memberFound: found).uniqueMember(named: "racer")
        }
        #expect(match([first]) == "12")
        #expect(match([first, other]) == nil)
        #expect(match([first], found: false) == nil)
        #expect(match([]) == nil)
    }

    @Test func archiveRequiresBestLapAndPositionOrConsecutiveLaps() throws {
        let times = [28_000, 28_100, 28_200, 28_300]
        var driver = DriverResult(id: 1, position: "2", name: "Racer", kart: nil, laps: 4, bestLap: "28.000")
        driver.lapResults = times.enumerated().map { LapResult(id: $0.offset, number: $0.offset + 1, time: $0.element) }
        let finish = try #require(PilotRaceMatch.Finish(driver))
        func profile(_ rank: String?, _ best: Int?, _ laps: [Int] = []) -> PrimoMemberProfile {
            .init(nickname: "Racer", portrait: nil, skill: nil, skillPoints: nil, distance: nil, lapCount: nil,
                  sessions: nil, races: nil, lastRank: rank, lastBestLap: best,
                  lastLaps: laps.enumerated().map { .init(number: $0.offset + 1, milliseconds: $0.element) }, historyPageSize: nil)
        }
        #expect(profile("2", 28_000).confirms(finish))
        #expect(profile(nil, 28_000, times).confirms(finish))
        #expect(!profile("1", 28_000).confirms(finish))
        #expect(!profile("2", 29_000, times).confirms(finish))
        #expect(!profile(nil, 28_000, times.reversed()).confirms(finish))
    }
}

struct PrimoLatestRaceTests {
    @Test func onlyLinksTheNewestRaceWithMatchingRankAndLap() {
        let profile = PrimoMemberProfile(nickname: nil, portrait: nil, skill: nil, skillPoints: nil, distance: nil,
                                         lapCount: nil, sessions: nil, races: nil, lastRank: "2", lastBestLap: 28_123,
                                         lastLaps: [], historyPageSize: 10)
        func race(_ id: String, rank: String?, lap: String?) -> PrimoPersonalRace {
            .init(id: id, name: "Race", date: nil, track: nil, kart: nil, rank: rank, bestLap: lap)
        }
        let match = race("1", rank: "2", lap: "28.123")
        #expect(profile.latestRace(in: [match])?.id == "1")
        #expect(profile.latestRace(in: []) == nil)
        #expect(profile.latestRace(in: [race("2", rank: "2", lap: "28.124"), match]) == nil)
        #expect(profile.latestRace(in: [race("2", rank: "1", lap: "28.123"), match]) == nil)
        #expect(profile.latestRace(in: [race("2", rank: nil, lap: nil)]) == nil)
    }
}

struct LapTimeScaleTests {
    @Test func usesElapsedTimeRatherThanRank() {
        let scale = LapTimeScale([31_000, 30_000, 30_000, 34_000, 0, -1])
        #expect(scale.fraction(30_000) == 0)
        #expect(scale.fraction(31_000) == 0.25)
        #expect(scale.fraction(34_000) == 1)
        #expect(scale.fraction(0) == nil)
        #expect(scale.fraction(nil) == nil)
    }

    @Test func onlyLongLeaderboardsSkipColor() {
        let times = Array(30_000...30_050)
        #expect(LapTimeScale.leaderboard(times, time: { $0 }).fraction(30_000) == nil)
        #expect(LapTimeScale.leaderboard(Array(times.prefix(10)), time: { $0 }).fraction(30_000) == 0)
        #expect(LapTimeScale(times).fraction(30_000) == 0)
    }

    @Test func noComparisonIsNeutral() {
        #expect(LapTimeScale.empty.fraction(31_000) == nil)
        #expect(LapTimeScale([31_000]).fraction(31_000) == nil)
        #expect(LapTimeScale([31_000, 31_000]).fraction(31_000) == nil)
    }

    @Test func comparesEachSectorIndependentlyAndSkipsMarkedLaps() {
        let table = LapTimeTable([
            LapResult(id: 1, number: 1, time: 31_000, sectors: [10_000, 21_000]),
            LapResult(id: 2, number: 2, time: 30_000, sectors: [11_000, 19_000]),
            LapResult(id: 3, number: 3, time: 32_000, sectors: [nil]),
            LapResult(id: 4, number: 4, time: 60_000, sectors: [30_000, 30_000], isPaceLap: false)
        ])
        #expect(table.laps.fraction(31_000) == 0.5)
        #expect(table.sectors[0].fraction(10_000) == 0)
        #expect(table.sectors[1].fraction(21_000) == 1)
    }
}

struct LocalPrivacyTests {
    #if DEBUG
    @Test func removesSensitiveFieldsFromExports() {
        let report = "HTTP 200\nuser@example.com\nCookie: test=abc\nAuthorization: Bearer abc\nhttps://example.com/?value=abc\npassword=abc"
        let safe = DebugText.sanitized(report)
        #expect(safe.contains("HTTP 200"))
        #expect(!safe.contains("abc"))
        #expect(!safe.contains("example.com"))
    }
    #endif

    @Test @MainActor func resetRemovesLocalDataAndCanBeRepeated() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let cache = folder.appending(path: "index")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let library = PilotLibrary(defaults: defaults, cacheDirectory: cache)
        let pilot = ActivityBoxFavoritePilot(track: .premium, id: "1", name: "Rider")
        library.toggleFavorite(pilot)
        defaults.set(Data([1]), forKey: "archivePilotIndex.premium")
        let laps = folder.appending(path: "laps")
        let races = folder.appending(path: "races")
        try Data().write(to: laps)
        try Data().write(to: races)
        let lapStore = ActivityBoxKartLapStore(archiveURL: laps)
        let raceStore = ActivityBoxLiveArchiveStore(archiveURL: races)
        await library.indexSchedule.run(on: .premium) { _, _ in
            try? library.clearLocalData()
            return ["stale-result"]
        }
        #expect(defaults.data(forKey: "pilotIndexSchedule.v1.premium") == nil)
        for _ in 0..<2 {
            try library.clearLocalData()
            try await lapStore.clearLocalData()
            try await raceStore.clearLocalData()
        }
        #expect(!library.isFavorite(pilot))
        #expect(defaults.data(forKey: "archivePilotIndex.premium") == nil)
        #expect(defaults.data(forKey: "pilotLibrary") == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}

struct DemoCircuitTests {
    @Test func demoLoginOnlyReservesOneAddress() {
        #expect(DemoLogin.isReserved("demo@demo.com"))
        #expect(DemoLogin.isReserved("  DEMO@Demo.com\n"))
        #expect(!DemoLogin.isReserved("demo"))
        #expect(!DemoLogin.isReserved("demo+guest@demo.com"))
        #expect(!DemoLogin.isReserved("demo@demo.com.example"))
        #expect(!DemoLogin.isReserved(""))
    }

    private let circuit = DemoCircuit(now: Date(timeIntervalSince1970: 1_800_000_000))
    private let track = DemoCircuit.track

    @Test func personalArchiveAndSectorTimesAgree() async throws {
        let demo = DemoAccount(circuit: circuit)
        let account = try #require(await demo.account(on: track))
        let archive = circuit.history(track: track, before: nil).days.flatMap(\.heats)
        #expect(archive.count == 20)
        #expect(account.races.map(\.id) == archive.map { String($0.id) })
        #expect(account.raceLicenseQR == DemoCircuit.license)
        #expect(account.raceLicenseSignInCode == nil)
        for summary in account.races {
            let details = try await demo.race(summary, on: track)
            #expect(details.startedAt == summary.startedAt)
            #expect(summary.personalDriver(in: details) == 1)
            #expect(summary.winnerPilotID == details.drivers.first?.activityBoxPersonID)
            #expect(Set(details.drivers.compactMap(\.kart)).count == 8)
            for driver in details.drivers {
                #expect(driver.lapResults.count == 12)
                #expect(driver.lapResults.compactMap(\.time).min() == ArchiveTime.milliseconds(driver.bestLap))
                #expect(driver.lapResults.allSatisfy { $0.sectors.compactMap { $0 }.reduce(0, +) == $0.time })
            }
        }
    }

    @Test func rankingScopesFollowArchive() async throws {
        let demo = DemoAccount(circuit: circuit)
        for period in TimingPeriod.allCases {
            let scope = TimingRankingScope(track: track, period: period)
            let ranking = circuit.pilotRankings(for: scope)
            let records = try #require(await demo.pilotRankings(on: track, period: period))
            #expect(records.compactMap(\.lapTime) == ranking.map(\.bestLap))
            #expect(ranking.count == 8)
            let karts = circuit.kartRankings(for: scope)
            #expect(karts.count == 8)
            #expect(karts.first?.bestLap == ranking.first?.bestLap)
            #expect(karts.allSatisfy { $0.sample?.averageLap != nil })
        }
    }

    @Test func replayUsesActualCrossingsAndRepeats() throws {
        let initial = circuit.snapshot(at: circuit.now)
        let later = circuit.snapshot(at: circuit.now.addingTimeInterval(40))
        #expect(initial.id == later.id)
        #expect(initial.drivers.count == 8)
        for row in initial.drivers {
            let next = try #require(later.drivers.first { $0.id == row.id })
            #expect((next.laps ?? 0) > (row.laps ?? 0))
            let driver = try #require(circuit.races[0].details.drivers.first { $0.profile == row.profile(on: track) })
            let count = try #require(row.laps)
            #expect(count > 0)
            #expect(row.lastLap == driver.lapResults.prefix(count).last?.time)
        }
        let repeated = circuit.snapshot(at: circuit.now.addingTimeInterval(400))
        #expect(repeated.id != initial.id)
        #expect(repeated.drivers.map(\.lastLap) == initial.drivers.map(\.lastLap))
    }

    @MainActor @Test func sessionIsSeparateAndEditsAreTemporary() async throws {
        let demo = DemoSession()
        defer { demo.clear() }
        let services = demo.services
        let account = try #require(try await services.activityBoxAccounts.account(on: track))
        let race = try #require(account.races.first)
        let result = try await RaceDestination.activityBox(track, race).results(using: services)
        #expect(result.personalDriverID == 1)
        let pilot = try #require(demo.pilots.myProfile(on: track))
        #expect(pilot.displayName == "Nova")
        #expect(demo.pilots.unifiedFavorites(on: track).count == 1)
        #expect(services.pilots.profileURL(pilot.reference, period: .day) == nil)
        let snapshots = TabSnapshots()
        snapshots.profiles[track] = (pilot.reference, TimingProfile(name: "Old", lapCount: nil, heatCount: nil, results: []))
        let loader = PilotArchiveLoader()
        await loader.load(pilot, services: services, library: demo.pilots, preview: false, snapshots: snapshots)
        #expect(loader.profile?.results.isEmpty == false)
        #expect(snapshots.profiles[track]?.profile.results.isEmpty == false)
        var fields = ActivityBoxProfileFields(account.profile)
        fields.firstName = "Sample"
        try await services.activityBoxAccounts.updateProfile(.fields(fields), owner: account.profile.personId, on: track)
        let edited = try await services.activityBoxAccounts.account(on: track)
        #expect(edited?.profile.firstName == "Sample")
        demo.clear()
        #expect(demo.defaults.data(forKey: "pilotLibrary") == nil)
        let next = await DemoAccount(circuit: circuit).account(on: track)
        #expect(next?.profile.firstName == account.profile.firstName)
    }
}

@MainActor
struct PortraitCacheTests {
    private let key = PortraitCache.Key.activityBox(.premium, "42", nil)

    @Test func sharesConcurrentRequestsAndKeepsClubsAndVersionsSeparate() async {
        let cache = PortraitCache()
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }
        var calls = 0
        let first = Task {
            await cache.image(key) {
                calls += 1
                await Task.yield()
                return photo
            }
        }
        let second = await cache.image(key) {
            calls += 1
            await Task.yield()
            return photo
        }
        #expect(await first.value === photo)
        #expect(second === photo)
        #expect(calls == 1)
        #expect(cache.cached(key) === photo)
        #expect(cache.cached(.activityBox(.revo, "42", nil)) == nil)
        #expect(cache.cached(.activityBox(.premium, "42", UUID())) == nil)
        cache.clear()
        #expect(cache.cached(key) == nil)
    }

    @Test func expiredMissingAndOversizeImagesAreNotReused() async {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }
        for cache in [PortraitCache(lifetime: .zero), PortraitCache(budget: 1)] {
            let loaded = await cache.image(key) { photo }
            #expect(loaded === photo)
            #expect(cache.cached(key) == nil)
        }
        let cache = PortraitCache()
        _ = await cache.image(key) { nil }
        let retry = await cache.image(key) { photo }
        #expect(retry === photo)
    }

    @Test func clearingCancelsPendingLoads() async {
        let cache = PortraitCache()
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }
        let loaded = await cache.image(key) {
            cache.clear()
            return photo
        }
        #expect(loaded == nil)
        #expect(cache.cached(key) == nil)
    }
}

struct TabCacheTests {
    @Test func readsDoNotExtendLifetimeAndRefreshReplacesSnapshot() {
        var cache = TabCache<String, Int>(seconds: 60)
        let start = ContinuousClock.now
        cache.save(1, for: "club", now: start)
        #expect(cache.value(for: "club", now: start + .seconds(59)) == 1)
        #expect(cache.value(for: "club", now: start + .seconds(60)) == nil)
        cache.save(2, for: "club", now: start + .seconds(61))
        #expect(cache.value(for: "club", now: start + .seconds(62)) == 2)
        cache.remove("club")
        #expect(cache.value(for: "club", now: start + .seconds(62)) == nil)
    }

    @Test func cacheSeparatesClubsAndEvictsOldestSnapshot() {
        var cache = TabCache<String, Int>(seconds: 120, limit: 2)
        let start = ContinuousClock.now
        cache.save(1, for: "first", now: start)
        cache.save(2, for: "second", now: start + .seconds(1))
        cache.save(3, for: "third", now: start + .seconds(2))
        #expect(cache.value(for: "first", now: start + .seconds(3)) == nil)
        #expect(cache.value(for: "second", now: start + .seconds(3)) == 2)
        #expect(cache.value(for: "third", now: start + .seconds(3)) == 3)
    }
}

extension TabCacheTests {
    @MainActor @Test func historyPreviewRequiresMatchingClubAndAccount() {
        let snapshots = TabSnapshots()
        snapshots.history[.premium] = ("pilot", [])
        #expect(snapshots.savedRaces(on: .premium, personID: "pilot")?.isEmpty == true)
        #expect(snapshots.savedRaces(on: .premium, personID: "other") == nil)
        #expect(snapshots.savedRaces(on: .premium, personID: nil) == nil)
        #expect(snapshots.savedRaces(on: .drive, personID: "pilot") == nil)
    }
}
