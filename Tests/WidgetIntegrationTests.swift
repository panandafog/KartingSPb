import KartingCore
import SwiftUI
import WidgetKit
import XCTest
@testable import Karting

final class WidgetIntegrationTests: XCTestCase {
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
            for (name, stats) in [("pit", linked), ("primo", primo), ("empty", ClubWidgetStats(club: "Drive"))] {
                for width in [155, 329] {
                    let view = ClubStatsView(family: width == 155 ? .systemSmall : .systemMedium, stats: stats, strings: strings)
                        .padding(16).background(Color(red: 0.09, green: 0.095, blue: 0.11))
                        .environment(\.locale, Locale(identifier: language))
                        .environment(\.colorScheme, .dark)
                    let renderer = ImageRenderer(content: view)
                    renderer.proposedSize = .init(width: CGFloat(width), height: 155)
                    renderer.scale = 2
                    let image = try XCTUnwrap(renderer.uiImage)
                    XCTAssertEqual(image.size, CGSize(width: CGFloat(width), height: 155))
                    let file = XCTAttachment(image: image)
                    file.name = "\(language)-\(name)-\(width)"
                    file.lifetime = .keepAlways
                    add(file)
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
        for language in ["ru", "en"] {
            let url = try XCTUnwrap(Bundle.main.builtInPlugInsURL).appendingPathComponent("RaceWidget.appex/\(language).lproj")
            let strings = try XCTUnwrap(Bundle(url: url))
            for key in ["My pace", "Driver overview", "Podiums", "Average", "Race bests"] {
                XCTAssertNotEqual(strings.localizedString(forKey: key, value: "missing", table: nil), "missing")
            }
            for (name, stats) in [("pit", pit), ("primo", primo), ("one", one), ("empty", ClubWidgetStats(club: "Drive"))] {
                for style in [ClubWidgetStyle.pace, .overview] {
                    let height: CGFloat = style == .pace ? 155 : 345
                    let view = ClubStatsView(family: style == .pace ? .systemMedium : .systemLarge,
                                             stats: stats, strings: strings, style: style)
                        .padding(16).background(Color(red: 0.09, green: 0.095, blue: 0.11))
                        .environment(\.locale, Locale(identifier: language))
                        .environment(\.colorScheme, .dark)
                    let renderer = ImageRenderer(content: view)
                    renderer.proposedSize = .init(width: 329, height: height)
                    renderer.scale = 2
                    let image = try XCTUnwrap(renderer.uiImage)
                    XCTAssertEqual(image.size, CGSize(width: 329, height: height))
                    let file = XCTAttachment(image: image)
                    file.name = "\(language)-\(name)-\(style)"
                    file.lifetime = .keepAlways
                    add(file)
                }
            }
        }
    }
}
