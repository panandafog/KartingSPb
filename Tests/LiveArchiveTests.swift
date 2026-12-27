import Foundation
import KartingCore
import Testing
@testable import Karting

struct LiveArchiveTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var file: URL { folder.appending(path: "archive.json") }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func frame(_ lap: Int, id: String = "12", phase: LiveRace.Phase = .running,
                       person: String? = "100") -> LiveRace {
        let row = LiveDriver(id: "1", name: "Pilot", kart: "4", laps: lap, lastLap: 32_000, activityBoxPersonID: person)
        return LiveRace(id: id, name: "Rental", drivers: [row], flag: phase)
    }

    private func finish(_ store: ActivityBoxLiveArchiveStore, _ id: String, offset: TimeInterval = 0) async {
        await store.observe(frame(0, id: id), on: .premium, at: now.addingTimeInterval(offset))
        await store.observe(frame(1, id: id, phase: .finished), on: .premium, at: now.addingTimeInterval(offset + 32))
    }

    @Test func unreadableArchiveIsRetriedBeforeNewFinishesAreWritten() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        #expect(await store.recordedRaces(on: .premium).isEmpty)
        await finish(store, "B", offset: 60)
        #expect(await store.recordedRaces(on: .premium).count == 1)
        try FileManager.default.removeItem(at: file)
        await finish(ActivityBoxLiveArchiveStore(archiveURL: file), "A")
        await finish(store, "C", offset: 120)
        let reopened = ActivityBoxLiveArchiveStore(archiveURL: file)
        let races = await reopened.recordedRaces(on: .premium)
        #expect(races.map(\.firstObservedAt) == [now.addingTimeInterval(120), now.addingTimeInterval(60), now])
    }

    @Test func oneDamagedRecordDoesNotHideTheRestOfTheArchive() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        await finish(ActivityBoxLiveArchiveStore(archiveURL: file), "A")
        let archive = try Data(contentsOf: file)
        let damaged = Data("[{}, ".utf8) + archive.dropFirst()
        try damaged.write(to: file)
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        #expect(await store.recordedRaces(on: .premium).count == 1)
        #expect(try Data(contentsOf: file) == damaged)
        await finish(store, "B", offset: 60)
        let recovery = file.appendingPathExtension("recovery")
        let copies = try FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
        #expect(copies.count == 1)
        let copy = try #require(copies.first)
        #expect(try Data(contentsOf: copy) == damaged)
        let reopened = ActivityBoxLiveArchiveStore(archiveURL: file)
        #expect(await reopened.recordedRaces(on: .premium).count == 2)
        try await reopened.clearLocalData()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func truncatedFileIsPreservedOnceAndClearAlsoDropsPendingResults() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = Data(#"[{"id":"truncated"#.utf8)
        try partial.write(to: file)
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        #expect(await store.recordedRaces(on: .premium).isEmpty)
        #expect(try Data(contentsOf: file) == partial)
        await finish(store, "A")
        await finish(store, "B", offset: 60)
        let recovery = file.appendingPathExtension("recovery")
        let copies = try FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
        #expect(copies.count == 1)
        let copy = try #require(copies.first)
        #expect(try Data(contentsOf: copy) == partial)
        let reopened = ActivityBoxLiveArchiveStore(archiveURL: file)
        #expect(await reopened.recordedRaces(on: .premium).count == 2)
        // Force a failed atomic write after loading the archive.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        await finish(reopened, "C", offset: 120)
        #expect(await reopened.recordedRaces(on: .premium).count == 3)
        try await reopened.clearLocalData()
        #expect(await reopened.recordedRaces(on: .premium).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func kartTimesSurviveUnavailableStorageAndRepeatedHeatNames() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        func sample(_ time: Int) -> ActivityBoxLiveKartSamples {
            .init(heat: .init(name: "Rental", timestamp: nil), participantIDs: [1], lapsByKart: ["4": time])
        }
        let store = ActivityBoxKartLapStore(archiveURL: file)
        await store.record(sample(33_000), on: .premium, at: now.addingTimeInterval(60), localHeatKey: "B")
        await store.record(sample(32_000), on: .premium, at: now.addingTimeInterval(92), localHeatKey: "B")
        try FileManager.default.removeItem(at: file)
        let restored = ActivityBoxKartLapStore(archiveURL: file)
        await restored.record(sample(30_000), on: .premium, at: now, localHeatKey: "A")
        let end = now.addingTimeInterval(120)
        #expect(await store.kartStatistics(for: .day, on: .premium, now: end).first?.heatCount == 2)
        let reopened = ActivityBoxKartLapStore(archiveURL: file)
        let result = try #require(await reopened.kartStatistics(for: .day, on: .premium, now: end).first)
        #expect(result.bestLap == 30_000 && result.averageLap == 31_000 && result.heatCount == 2)
    }

    @Test func emptyFinishPacketCanBeFollowedByTheActualResults() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        await store.observe(frame(0), on: .premium, at: now)
        await store.observe(frame(1, person: nil), on: .premium, at: now.addingTimeInterval(32))
        let empty = LiveRace(id: "12", name: "Rental", drivers: [], flag: .finished)
        await store.observe(empty, on: .premium, at: now.addingTimeInterval(63))
        #expect(await store.recordedRaces(on: .premium).isEmpty)
        await store.observe(frame(2, phase: .finished, person: nil), on: .premium, at: now.addingTimeInterval(64))
        let result = try #require(await store.recordedRaces(on: .premium).first)
        #expect(result.drivers.first?.personID == "100")
        #expect(result.drivers.first?.laps.map(\.number) == [1, 2])
    }

    @Test func lapHistoryStartsOverWhenAnUnnumberedHeatRestarts() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        var previous: LiveRace?
        for (index, lap) in [0, 1, 2, 0, 1].enumerated() {
            let date = now.addingTimeInterval(Double(index * 30))
            let row = LiveDriver(id: "1", kart: "4", laps: lap, lastLap: 31_000 + index)
            var sample = LiveRace(id: "0:Rental", name: "Rental", drivers: [row], flag: index == 4 ? .finished : .running)
            sample.identifySession(after: previous, at: date)
            await store.observe(sample, on: .premium, at: date)
            previous = sample
        }
        let result = try #require(await store.recordedRaces(on: .premium).first)
        #expect(result.firstObservedAt == now.addingTimeInterval(90))
        #expect(result.drivers.first?.laps.map(\.time) == [31_004])
    }

    @Test func reusedDriverSlotCannotInheritAnotherPilotsLapsOrKartChanges() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        let other = LiveDriver(id: "2", name: "Other", kart: "6", laps: 0)
        for lap in 0...4 {
            let row = LiveDriver(id: "1", name: "Pilot", kart: lap == 2 ? "8" : "4", laps: lap,
                                 lastLap: 32_000, activityBoxPersonID: lap == 4 ? "200" : "100")
            let sample = LiveRace(id: "12", name: "Rental", drivers: lap == 3 ? [other] : [row, other],
                                  flag: lap == 4 ? .finished : .running)
            await store.observe(sample, on: .premium, at: now.addingTimeInterval(Double(lap * 30)))
        }
        let result = try #require(await store.recordedRaces(on: .premium).first)
        #expect(result.drivers.first?.personID == nil)
        #expect(result.drivers.first?.laps.isEmpty == true)
        #expect(result.kartChanges?.isEmpty == true)
        #expect(result.bestLapByKart.isEmpty)
    }

    @Test func aDelayedFinishCannotCloseAnActiveRace() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        await store.observe(frame(1), on: .premium, at: now)
        await store.observe(frame(0, phase: .finished), on: .premium, at: now.addingTimeInterval(-15))
        await store.observe(frame(2, phase: .finished), on: .premium, at: now.addingTimeInterval(30))
        let races = await store.recordedRaces(on: .premium)
        #expect(races.count == 1 && races.first?.drivers.first?.lapCount == 2)
    }

    @Test func staleStateCannotSurviveALongReconnectOrAClockCorrection() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        await store.observe(frame(0), on: .premium, at: now)
        await store.beginConnection(on: .premium)
        await store.observe(frame(1, phase: .finished), on: .premium, at: now.addingTimeInterval(600))
        #expect(await store.recordedRaces(on: .premium).isEmpty)
        await store.beginConnection(on: .premium)
        await finish(store, "B")
        #expect(await store.recordedRaces(on: .premium).first?.firstObservedAt == now)
    }

    @Test func aKartNumberAloneCannotCarryAPersonIdentifier() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ActivityBoxLiveArchiveStore(archiveURL: file)
        for lap in 0...1 {
            let anonymous = LiveDriver(id: "kart:9", kart: "9", laps: lap, activityBoxPersonID: lap == 0 ? "900" : nil)
            let race = LiveRace(id: "12", name: "Rental", drivers: frame(lap).drivers + [anonymous],
                                flag: lap == 0 ? .running : .finished)
            await store.observe(race, on: .premium, at: now.addingTimeInterval(Double(lap * 30)))
        }
        let result = try #require(await store.recordedRaces(on: .premium).first)
        #expect(result.drivers.count == 2)
        #expect(result.drivers.last?.personID == nil)
    }
}
