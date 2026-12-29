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

struct EngineerPreviousPilotTests {
    private struct Feed: LiveTimingSource {
        let origin: LiveTimingOrigin
        let race: LiveRace

        func listen(to track: RaceTrack, onEvent: @escaping @Sendable (LiveTimingEvent) async throws -> Void) async throws {
            try await onEvent(.connected(origin))
            try await onEvent(.update(receivedAt: .now, race: race))
            try await Task.sleep(for: .seconds(30))
        }
    }

    // The public archive has its own driver IDs and no Activity Box account ID.
    private struct Archive: RaceArchive {
        let circuit = DemoCircuit(now: Date(timeIntervalSince1970: 1_767_225_600))
        var olderDriverID = 41

        func publicHistory(track: RaceTrack, before cursor: Int?) -> ArchivePage {
            circuit.publicHistory(track: track, before: cursor)
        }

        func results(track: RaceTrack, heat: HeatSummary) throws -> HeatDetails {
            var details = try circuit.results(track: track, heat: heat)
            let id = heat.id == circuit.races[1].heat.id ? olderDriverID : 41
            for index in details.drivers.indices {
                details.drivers[index].activityBoxPersonID = nil
                if details.drivers[index].id == 1 {
                    details.drivers[index].profile = TimingProfileReference(track: track, kind: .driver, id: id)
                }
            }
            return details
        }

        func history(track: RaceTrack, before cursor: Int?) -> ArchivePage { circuit.history(track: track, before: cursor) }
        func startTime(track: RaceTrack, heatID: Int) -> Date? { circuit.startTime(track: track, heatID: heatID) }
        func pilotSearchPage(track: RaceTrack, before cursor: Int?) -> (ArchivePage, [Pilot]) { (ArchivePage(days: []), []) }
        func protocolPilots(track: RaceTrack, heatID: Int) -> [Pilot] { [] }

        func ranking(_ index: Int, kart: String? = nil, extraMilliseconds: Int = 0) throws -> ActivityBoxPilotRanking {
            let race = circuit.races[index]
            let driver = try #require(race.details.drivers.first { $0.id == 1 })
            let lap = try #require(ArchiveTime.milliseconds(driver.bestLap))
            let slot = race.start.addingTimeInterval(-5 * 60)
            return ActivityBoxPilotRanking(position: 1, participant: driver.name, profileID: .init("100"),
                                           kart: kart ?? driver.kart, date: slot.ISO8601Format(),
                                           score: ArchiveTime.formatted(lap + extraMilliseconds))
        }
    }

    @Test func confirmsTheDriverWhenTheHeatStartsFiveMinutesAfterTheSlot() async throws {
        let archive = Archive()
        let link = await EngineerRequest.previousPilot(on: .premium, owner: "100", records: [try archive.ranking(0)], archive: archive)
        #expect(link?.activityBox.id == "100")
        #expect(link?.archive.reference == TimingProfileReference(track: .premium, kind: .driver, id: 41))
    }

    @Test func differentDriverIDsInTwoSlotsAreAmbiguous() async throws {
        let archive = Archive(olderDriverID: 42)
        let records = try [archive.ranking(0), archive.ranking(1)]
        // A shorter online ranking must not hide a conflict already present in the cache.
        let link = await EngineerRequest.previousPilot(on: .premium, owner: "100", records: records, archive: archive) {
            [records[0]]
        }
        #expect(link == nil)
    }

    @Test func theSameDriverInTwoSlotsIsOneMatch() async throws {
        let archive = Archive()
        let records = try [archive.ranking(0), archive.ranking(1)]
        let link = await EngineerRequest.previousPilot(on: .premium, owner: "100", records: records, archive: archive)
        #expect(link?.archive.reference.id == 41)
    }

    @Test func bothTheKartAndTheExactBestLapMustMatch() async throws {
        let archive = Archive()
        for record in try [archive.ranking(0, kart: "99"), archive.ranking(0, extraMilliseconds: 1)] {
            let link = await EngineerRequest.previousPilot(on: .premium, owner: "100", records: [record], archive: archive)
            #expect(link == nil)
        }
    }

    @Test func emptyCacheAndEmptyRankingTriggerOnlyOneRequest() async {
        await confirmation("Ranking requested once", expectedCount: 1) { requested in
            let link = await EngineerRequest.previousPilot(on: .premium, owner: "100", records: [], archive: Archive()) {
                requested()
                return []
            }
            #expect(link == nil)
        }
    }

    @MainActor @Test func aRestartOnTheSameTrackRejectsThePreviousRequestAndFindsMeAgain() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = PilotLibrary(defaults: defaults)
        let profile = try JSONDecoder().decode(ActivityBoxProfile.self, from: Data(#"{"personId":"100","name":"Nova"}"#.utf8))
        library.setActivityBoxAccount(profile, on: .premium)
        let archive = Archive()
        let record = try archive.ranking(0)
        let audio = EngineerAudioSession(outputPorts: { [.headphones] }, activate: {}, deactivate: {}, makeUtterance: { _, _ in nil })
        let engineer = RaceEngineer(settings: .init(), audio: audio)
        let scope = LiveTimingModel.Scope(track: .premium, api: .activityBox, signedIntoActivityBox: true)
        let request = EngineerRequest(scope: scope, profile: .activityBox("100"))
        engineer.waitForMe(request)
        let first = try #require(engineer.waitingSessionID)
        await engineer.prepareTimingPilot(library: library, archive: archive) { _ in
            await MainActor.run {
                guard let pending = engineer.waitingFor else {
                    Issue.record("Expected an active wait during the first lookup")
                    return
                }
                engineer.cancelWait()
                engineer.waitForMe(pending)
            }
            return [record]
        }
        #expect(engineer.waitingSessionID != nil && engineer.waitingSessionID != first)
        #expect(engineer.timingPilot == nil)

        await engineer.prepareTimingPilot(library: library, archive: archive) { _ in [record] }
        let reference = try #require(engineer.timingReference(on: .premium, owner: "100", library: library))
        #expect(reference.id == 41)
        #expect(engineer.timingReference(on: .premium, owner: "200", library: library) == nil)
        #expect(engineer.timingReference(on: .revo, owner: "100", library: library) == nil)
        #expect(library.myProfile(on: .premium) == nil)

        let row = LiveDriver(id: "ab1", name: "Nova", kart: "9", laps: 1, bestLap: 32005)
        let other = LiveDriver(id: "ab2", name: "Nova", kart: "3", laps: 1, bestLap: 32010)
        let race = LiveRace(id: "current", name: "Race", drivers: [row, other], flag: .running)
        let board = LiveRace(id: "150", name: "Race", drivers: [
            LiveDriver(id: "42", name: "Nova", kart: "3", bestLap: 32010),
            LiveDriver(id: "41", name: "Nova", kart: "9", bestLap: 32005)
        ])
        // Drive the background monitor with two independent feeds. Neither primary row
        // has a person ID, and the same nickname appears twice in reverse order.
        let monitor = PersonalRaceMonitor(engineer: engineer)
        let model = monitor.board(.premium)
        let primary = Task { await model.watch(scope: scope, source: Feed(origin: .activityBox, race: race), engineer: engineer) }
        defer { primary.cancel(); monitor.disconnect() }
        for _ in 0..<100 where model.race == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(model.race != nil)
        monitor.enterBackground(library: library, primo: PrimoSession())
        let secondary = Task { await model.watchPublicBoard(scope: scope, source: Feed(origin: .standard, race: board)) }
        defer { secondary.cancel() }
        for _ in 0..<250 where engineer.entry == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(engineer.entry?.driver.id == row.id)
        #expect(!engineer.startedAutomatically)
        #expect(engineer.waitingSessionID == nil)
        #expect(engineer.timingPilot?.archive.reference == reference)
        engineer.stop()
        #expect(engineer.timingPilot == nil && library.myProfile(on: .premium) == nil)
    }

    @MainActor @Test func aCachedRankingCanStartAManualLookupWithoutPersistingALink() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let library = PilotLibrary(defaults: defaults, cacheDirectory: directory)
        let owner = ActivityBoxFavoritePilot(track: .premium, id: "100", name: "Nova")
        library.setActivityBoxSession(true, on: .premium)
        library.unlink(owner)
        let archive = Archive()
        library.indexResults(on: .premium, rankings: [try archive.ranking(0)])
        library.releaseIndex()
        let records = await library.timingRecords(on: .premium, owner: owner.id)
        #expect(records.count == 1)
        #expect(await library.timingRecords(on: .revo, owner: owner.id).isEmpty)
        #expect(await library.timingRecords(on: .premium, owner: "200").isEmpty)
        let link = await EngineerRequest.previousPilot(on: .premium, owner: owner.id, records: records, archive: archive) {
            Issue.record("A confirmed cached ranking must not trigger a weekly ranking request")
            return nil
        }
        #expect(link?.archive.reference.id == 41)
        #expect(!library.allowsAutoLink(owner))
        #expect(library.archivePilot(for: owner) == nil)
    }
}
