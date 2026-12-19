import Foundation

enum ActivityBoxProfileProbe {
    private static let protocolRoutes = [
        "racestatistics.session", "activity-history.details", "racestatistics.sessionOverview", "racestatistics.raceresults"
    ]
    private static let profileRoutes = ["racestatistics.profile", "person.personSummary", "person.friends-profile"]
    static let experimentalRoutes = Set(profileRoutes + protocolRoutes)

    typealias Read = @Sendable (String, [URLQueryItem]) async throws -> Data

    struct Context: Sendable {
        let track: RaceTrack
        let owner: ActivityBoxProfile?
        let observedRaces: [ActivityBoxObservedRace]
        let archive: any RaceArchive
    }

    static func report(race: ActivityBoxRaceSummary, result: DriverResult, context: Context, read: @escaping Read) async throws -> String {
        let protocolQuery = [URLQueryItem(name: "sessionId", value: race.id)]
        async let settings = response("ranking.settingsV2", read: read)
        async let laps = response("racestatistics.laps", query: protocolQuery, read: read)
        let protocols = await requests(protocolRoutes, query: protocolQuery, read: read)
        try Task.checkCancellation()

        var evidence = protocolEvidence(protocols, race: race, result: result, owner: context.owner)
        let resources = Set(protocols.compactMap { resourceID(in: $0.1.data) })
        let rankingSettings = await settings
        let ivIDs = evidence.ivIDs
        async let rankings = rankingEvidence(settings: rankingSettings, protocolResources: resources, race: race, result: result, read: read)
        async let history = relatedEvidence(race: race, result: result, ivIDs: ivIDs, read: read)
        let lapResult = await laps
        evidence.append(lapEvidence(lapResult, rowIDs: evidence.rowIDs, controls: evidence.controls))
        evidence.append(liveEvidence(context.observedRaces, race: race, result: result))
        let rankingResult = await rankings
        evidence.append(rankingResult)
        evidence.append(await history)
        if evidence.ids.isEmpty {
            evidence.append(await archiveRankingEvidence(rankingResult.rankingCandidates, race: race, result: result, context: context))
        }
        try Task.checkCancellation()

        evidence.lines.append(contentsOf: await identityConclusion(evidence, raceID: race.id, read: read))
        try Task.checkCancellation()
        return evidence.lines.joined(separator: "\n")
    }

    private struct Evidence: Sendable {
        var lines: [String] = []
        var ids: Set<String> = []
        var ivIDs: Set<String> = []
        var rowIDs: Set<String> = []
        var controls: Set<ActivityBoxRaceParser.ProbeControl> = []
        var rankingCandidates: Set<ActivityBoxPilotRanking> = []

        mutating func append(_ more: Self) {
            lines.append(contentsOf: more.lines)
            ids.formUnion(more.ids)
            rankingCandidates.formUnion(more.rankingCandidates)
        }
    }

    private static func protocolEvidence(_ protocols: [(String, Response)], race: ActivityBoxRaceSummary,
                                         result: DriverResult, owner: ActivityBoxProfile?) -> Evidence {
        var evidence = Evidence(lines: [String(localized: "Activity Box · проверка участника")],
                                ids: Set([result.activityBoxPersonID].compactMap { $0 }))
        let kart = result.kartForBestLap ?? String(localized: "нет")
        let lap = result.bestLap ?? String(localized: "нет")
        let participant = String(localized: "Участник · \(result.name), карт лучшего круга \(kart), круг \(lap)")
        evidence.lines.append(participant)
        if let date = race.startedAt {
            let day = date.formatted(ArchiveTime.displayDate)
            let time = date.formatted(ArchiveTime.displayClock)
            evidence.lines.append(String(localized: "Старт протокола · \(day) \(time) МСК"))
        }
        for (route, response) in protocols {
            evidence.lines.append("\(route) · \(response.summary)")
            guard let data = response.data else { continue }
            let roster = ActivityBoxRaceParser.probeRoster(in: data, result: result, race: race, owner: owner)
            evidence.lines.append(contentsOf: roster.lines)
            if let personID = roster.personID { evidence.ids.insert(personID) }
            if let ivID = roster.ivID { evidence.ivIDs.insert(ivID) }
            if let rowID = roster.rowID { evidence.rowIDs.insert(rowID) }
            evidence.controls.formUnion(roster.controls)
        }
        return evidence
    }

    private struct LapIdentity: Decodable {
        let participantId: String?
        let personId: ActivityBoxPilotIdentity.PersonID?
        let activeParticipantId: ActivityBoxPilotIdentity.PersonID?
    }

    private static func lapEvidence(_ laps: Response, rowIDs: Set<String>, controls: Set<ActivityBoxRaceParser.ProbeControl>) -> Evidence {
        var evidence = Evidence(lines: ["racestatistics.laps · \(laps.summary)"])
        guard let data = laps.data, let rows = try? JSONDecoder().decode([LapIdentity].self, from: data),
              rowIDs.count == 1, let rowID = rowIDs.first else { return evidence }
        let matching = rows.filter { $0.participantId == rowID }
        evidence.ids = Set(matching.compactMap { $0.personId?.value })
        evidence.lines.append(String(localized: "Кругов по ключу строки участника · \(matching.count), personId · \(evidence.ids.count)"))
        let active = Set(matching.compactMap { $0.activeParticipantId?.value })
        let sharedRows = Set(rows.filter { row in
            row.participantId != rowID && row.activeParticipantId?.value.map(active.contains) == true
        }.compactMap(\.participantId))
        let sameRow = active == [rowID] ? String(localized: "да") : String(localized: "нет")
        let scope = String(localized: "значений \(active.count), равен id строки \(sameRow)")
        evidence.lines.append(String(localized: "activeParticipantId · \(scope), повторяется у других строк \(sharedRows.count)"))
        for control in controls.sorted(by: { $0.label < $1.label }) where !control.rowID.isEmpty {
            let values = Set(rows.filter { $0.participantId == control.rowID }.compactMap { $0.activeParticipantId?.value })
            let verdict = if values.isEmpty {
                String(localized: "отсутствует")
            } else if values == [control.personID] {
                String(localized: "совпал с personId")
            } else {
                String(localized: "отличается")
            }
            evidence.lines.append("\(control.label) · activeParticipantId \(verdict)")
        }
        return evidence
    }

    private static func liveEvidence(_ observed: [ActivityBoxObservedRace], race: ActivityBoxRaceSummary, result: DriverResult) -> Evidence {
        guard let start = race.startedAt, let finish = PilotRaceMatch.Finish(result) else {
            return Evidence(lines: [String(localized: "Сохранённое табло · мало данных для сверки с заездом")])
        }
        let sameRace = observed.filter { $0.startedAt.map(ActivityBoxRacePortraits.window(around: start).contains) == true }
        let rosters = sameRace.map { $0.details.drivers.filter(finish.matches) }
        let ids = Set(rosters.filter { $0.count == 1 }.compactMap { $0.first?.activityBoxPersonID })
        let elsewhere = observed.filter { entry in
            entry.drivers.contains { matchesName($0.name, result.name) && $0.personID != nil }
        }.count
        let summary = String(localized: "Сохранённое табло · заездов у старта \(sameRace.count), совпавших строк \(rosters.flatMap { $0 }.count)")
        return Evidence(lines: [String(localized: "\(summary), personId \(ids.count), записей с этим ником и ID всего \(elsewhere)")], ids: ids)
    }

    private static func matchesName(_ alias: String?, _ name: String) -> Bool {
        alias?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(
            name.trimmingCharacters(in: .whitespacesAndNewlines)
        ) == .orderedSame
    }

    private static func relatedEvidence(race: ActivityBoxRaceSummary, result: DriverResult, ivIDs: Set<String>, read: Read) async -> Evidence {
        guard let startedAt = race.startedAt else {
            return Evidence(lines: [String(localized: "Соседние личные протоколы · нет времени старта")])
        }
        let history = await response("activity-history.list", read: read)
        guard let data = history.data, let races = try? ActivityBoxRaceSummary.decodeList(data) else {
            return Evidence(lines: [String(localized: "Соседние личные протоколы · \(history.summary)")])
        }
        let datedRaces = races.compactMap { item -> (race: ActivityBoxRaceSummary, distance: TimeInterval)? in
            guard item.id != race.id, let date = item.startedAt, abs(date.timeIntervalSince(startedAt)) <= 48 * 3600 else { return nil }
            return (item, abs(date.timeIntervalSince(startedAt)))
        }
        let wins = Set(datedRaces.compactMap { item in
            item.race.winnerPilotID != nil && matchesName(item.race.winnerName, result.name) ? item.race.id : nil
        })
        let nearby = datedRaces.sorted {
            (wins.contains($0.race.id) ? 0 : 1, $0.distance) < (wins.contains($1.race.id) ? 0 : 1, $1.distance)
        }.prefix(4).map(\.race)
        let winnerHint = String(localized: "Личная история за ±48 ч · побед с этим ником и personId \(wins.count)")
        guard ivIDs.count == 1, let ivID = ivIDs.first else {
            return Evidence(lines: [winnerHint, String(localized: "Сверка соседних протоколов по ivId · требуется один согласованный ivId")])
        }
        var checked = 0
        var matches: [ActivityBoxRaceParser.RelatedProbe] = []
        for item in nearby {
            if Task.isCancelled { break }
            let query = [URLQueryItem(name: "sessionId", value: item.id)]
            guard let protocolData = await response("racestatistics.session", query: query, read: read).data else { continue }
            checked += 1
            if let match = ActivityBoxRaceParser.probeRelatedRoster(in: protocolData, name: result.name, ivID: ivID, race: item) {
                matches.append(match)
            }
        }
        let repeated = matches.filter(\.sameIVID)
        let linked = repeated.filter { !$0.personIDs.isEmpty }
        let candidates = Set(linked.flatMap(\.personIDs))
        let summary = String(localized: "Соседние личные протоколы · прочитано \(checked)/\(nearby.count), совпавший ник \(matches.count)")
        let total = candidates.count
        let info = String(localized: "совпавший ivId \(repeated.count), связь с personId в \(linked.count) заездах, разных кандидатов \(total)")
        let verified = linked.count >= 2 && candidates.count == 1 ? candidates : []
        return Evidence(lines: [winnerHint, "\(summary), \(info)"], ids: verified)
    }

    private static func resourceID(in data: Data?) -> String? {
        guard let data, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return (json["resourceId"] as? String) ?? (json["resourceId"] as? NSNumber)?.stringValue
    }
}

extension ActivityBoxProfileProbe {
    private static func rankingEvidence(settings: Response, protocolResources: Set<String>, race: ActivityBoxRaceSummary,
                                        result: DriverResult, read: @escaping Read) async -> Evidence {
        guard let data = settings.data,
              let decoded = try? JSONDecoder().decode(RankingSettings.self, from: data) else {
            return Evidence(lines: ["ranking.settingsV2 · \(settings.summary)"])
        }
        let resources = decoded.resources.filter { !$0.id.isEmpty }
        let resourceID = protocolResources.count == 1 ? protocolResources.first : nil
        let exact = resources.first { $0.id == resourceID }
        guard let resource = exact ?? resources.first, let start = race.startedAt,
              let bestLap = ArchiveTime.milliseconds(result.bestLap) else {
            return Evidence(lines: [String(localized: "Рекорды · отсутствует ресурс, старт или время лучшего круга")])
        }
        let groups = (resource.scoregroups ?? []).map(\.id).filter { !$0.isEmpty }
        var seen: Set<String> = []
        let distinct = groups.filter { seen.insert($0).inserted }
        let selectedGroups: [String?] = distinct.isEmpty ? [nil] : distinct.prefix(8).map(Optional.some)
        let window = raceWindow(start: start, result: result)
        let from = window.lowerBound.formatted(ArchiveTime.displayClock)
        let to = window.upperBound.formatted(ArchiveTime.displayClock)
        let scope = exact != nil ? String(localized: "ресурс из протокола") : String(localized: "первый опубликованный ресурс из \(resources.count)")
        var evidence = Evidence(lines: [
            String(localized: "Рекорды · \(scope), групп \(selectedGroups.count)/\(max(1, distinct.count))"),
            String(localized: "Окно заезда · \(from)–\(to) МСК")
        ])
        let slot = await rankingSweep(resource: resource.id, groups: selectedGroups, window: window, read: read)
        evidence.append(rankingMatches(slot, label: String(localized: "Заезд"), window: window, result: result, bestLap: bestLap))
        if evidence.ids.isEmpty {
            let shifted = ActivityBoxRankingTime.earlier(window)
            let earlier = await rankingSweep(resource: resource.id, groups: selectedGroups, window: shifted, read: read)
            evidence.append(rankingMatches(earlier, label: String(localized: "Заезд −1 ч"), window: shifted, result: result, bestLap: bestLap))
        }
        if evidence.ids.isEmpty, let day = ArchiveTime.day(containing: start) {
            let fullDay = await rankingSweep(resource: resource.id, groups: selectedGroups, window: day, read: read)
            evidence.append(rankingMatches(fullDay, label: String(localized: "День"), window: window, result: result, bestLap: bestLap))
        }
        if exact == nil, !protocolResources.isEmpty || resources.count > 1 {
            evidence.lines.append(String(localized: "Ресурс заезда не подтверждён, совпадения в рейтинге учитываются как подсказки."))
            evidence.ids.removeAll()
            evidence.rankingCandidates.removeAll()
        }
        return evidence
    }

    private static func raceWindow(start: Date, result: DriverResult) -> ClosedRange<Date> {
        let cap = start.addingTimeInterval(2 * 3600)
        let lastStamp = result.lapResults.compactMap(\.recordedAt).filter { $0 >= start && $0 <= cap }.max() ?? start
        let lapSeconds = result.lapResults.compactMap(\.time).reduce(0.0) { $0 + Double($1) / 1000 }
        let estimate = result.lapResults.isEmpty ? 30 * 60 : max(10 * 60, lapSeconds + 180)
        let end = min(cap, max(lastStamp.addingTimeInterval(90), start.addingTimeInterval(estimate)))
        return start.addingTimeInterval(-60)...end
    }

    private static func rankingSweep(resource: String, groups: [String?], window: ClosedRange<Date>,
                                     read: @escaping Read) async -> [Response] {
        let base = [URLQueryItem(name: "rscId", value: resource)]
            + ActivityBoxAccountClient.rankingDateParameters(window)
        return await withTaskGroup(of: (Int, Response).self) { tasks in
            let targets = Array((groups + groups).enumerated())
            var pending = targets.dropFirst(4).makeIterator()
            let request: @Sendable ((offset: Int, element: String?)) async -> (Int, Response) = { entry in
                let (index, group) = entry
                let order = URLQueryItem(name: "sorting", value: index < groups.count ? "0" : "1")
                let query = base + [order] + (group.map { [URLQueryItem(name: "scgId", value: $0)] } ?? [])
                return (index, await response("ranking.recordsV2", query: query, read: read))
            }
            for entry in targets.prefix(4) {
                tasks.addTask { await request(entry) }
            }
            var results: [(Int, Response)] = []
            while let entry = await tasks.next() {
                results.append(entry)
                if let next = pending.next(), !Task.isCancelled {
                    tasks.addTask { await request(next) }
                }
            }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    private static func rankingMatches(_ responses: [Response], label: String, window: ClosedRange<Date>,
                                       result: DriverResult, bestLap: Int) -> Evidence {
        var evidence = Evidence()
        let kart = ActivityBoxKartRecord.kartNumber(result.kartForBestLap)
        for (index, response) in responses.enumerated() {
            let prefix = String(localized: "Рекорды · \(label), запрос \(index + 1)")
            guard let data = response.data, let entries = try? JSONDecoder().decode([ActivityBoxPilotRanking].self, from: data) else {
                evidence.lines.append("\(prefix) · \(response.summary)")
                continue
            }
            let names = entries.filter { matchesName($0.participant, result.name) }
            let times = names.filter { $0.lapTime == bestLap }
            let byKart = times.filter { entry in
                guard let kart else { return false }
                return ActivityBoxKartRecord.kartNumber(entry.kart) == kart
            }
            let exact = byKart.filter { $0.recordedAt.map(window.contains) == true }
            let ids = Set(exact.compactMap(\.pilotID))
            if !exact.contains(where: { $0.pilotID == nil }) { evidence.ids.formUnion(ids) }
            evidence.rankingCandidates.formUnion(names)
            let counts = String(localized: "строк \(entries.count), ник \(names.count), + круг \(times.count), + карт \(byKart.count)")
            let namedIDs = Set(names.compactMap(\.pilotID)).count
            evidence.lines.append(String(localized: "\(prefix) · \(counts), + окно \(exact.count), personId \(ids.count), ID по нику \(namedIDs)"))
        }
        return evidence
    }

    private static func identityConclusion(_ evidence: Evidence, raceID: String, read: @escaping Read) async -> [String] {
        guard evidence.ids.count <= 1 else { return [String(localized: "Источники вернули разные personId.")] }
        let candidates = Set(evidence.rankingCandidates.compactMap(\.pilotID))
        let verified = evidence.ids.first
        guard let personID = verified ?? (candidates.count == 1 ? candidates.first : nil) else {
            return [String(localized: "Подтверждённого personId нет. Кандидатов из рейтинга \(candidates.count).")]
        }
        let canPrint = personID.range(of: #"\A[0-9]{1,24}\z"#, options: .regularExpression) != nil || UUID(uuidString: personID) != nil
        let identifier = canPrint ? personID : String(localized: "найден")
        let label = verified != nil ? String(localized: "Подтверждённый personId") : String(localized: "Кандидат personId по нику")
        let profile = await profileEvidence(personID: personID, raceID: raceID, read: read)
        let lines = ["\(label) · \(identifier)"] + profile.lines
        guard verified == nil else { return lines }
        let conclusion = profile.includesRace
            ? String(localized: "Профиль кандидата содержит проверяемый заезд.")
            : String(localized: "Связь кандидата с заездом не подтверждена.")
        return lines + [conclusion]
    }

    private static func profileEvidence(personID: String, raceID: String, read: @escaping Read) async -> (lines: [String], includesRace: Bool) {
        let personQuery = [URLQueryItem(name: "personId", value: personID)]
        var lines: [String] = []
        var includesRace = false
        for (route, response) in await requests(profileRoutes, query: personQuery, read: read) {
            lines.append("\(route) · \(response.summary)")
            if let data = response.data {
                let returnedIDs = profileIDs(in: data)
                let identity = if returnedIDs.isEmpty {
                    String(localized: "нет")
                } else if returnedIDs == [personID] {
                    String(localized: "совпал")
                } else {
                    String(localized: "отличается")
                }
                let sessions = profileSessionIDs(in: data)
                let found = sessions.contains(raceID)
                includesRace = includesRace || (returnedIDs == [personID] && found)
                let selected = found ? String(localized: "есть") : String(localized: "нет")
                lines.append(String(localized: "personId в ответе · \(identity), ID заездов \(sessions.count), выбранный заезд \(selected)"))
            }
        }
        return (lines, includesRace)
    }

    private static func profileSessionIDs(in data: Data) -> Set<String> {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let wrappers = ["profile", "person", "data"].compactMap { root[$0] as? [String: Any] }
        let arrays = ["races", "raceResults", "recentRaces", "sessions", "activities", "activityHistory"]
        let rows = ([root] + wrappers).flatMap { object in arrays.flatMap { object[$0] as? [[String: Any]] ?? [] } }
        return Set(rows.compactMap { ($0["sessionId"] as? String) ?? ($0["sessionId"] as? NSNumber)?.stringValue })
    }

    private static func requests(_ actions: [String], query: [URLQueryItem], read: @escaping Read) async -> [(String, Response)] {
        await withTaskGroup(of: (String, Response).self) { group in
            for action in actions {
                group.addTask { (action, await response(action, query: query, read: read)) }
            }
            var responses: [String: Response] = [:]
            for await (action, response) in group { responses[action] = response }
            return actions.compactMap { action in responses[action].map { (action, $0) } }
        }
    }

    private static func response(_ action: String, query: [URLQueryItem] = [], read: Read) async -> Response {
        do {
            try Task.checkCancellation()
            return .success(try await read(action, query))
        } catch let error as HTTPResponseError {
            return .failure(error.status.map { "HTTP \($0)" } ?? String(localized: "нет ответа"))
        } catch ActivityBoxAccountError.unavailable {
            return .failure(String(localized: "маршрут недоступен"))
        } catch {
            return .failure(String(localized: "запрос не завершён"))
        }
    }

    private struct ProfileIdentity: Decodable {
        let personId: ActivityBoxPilotIdentity.PersonID?
        let personID: ActivityBoxPilotIdentity.PersonID?
        let PersonId: ActivityBoxPilotIdentity.PersonID?
    }

    private static func profileIDs(in data: Data) -> Set<String> {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let wrappers = ["profile", "person", "data"].compactMap { root[$0] as? [String: Any] }
        return Set(([root] + wrappers).flatMap { object -> [String] in
            guard let payload = try? JSONSerialization.data(withJSONObject: object),
                  let decoded = try? JSONDecoder().decode(ProfileIdentity.self, from: payload) else { return [] }
            return [decoded.personId, decoded.personID, decoded.PersonId].compactMap { $0?.value }
        })
    }

    private enum Response: Sendable {
        case success(Data)
        case failure(String)

        var data: Data? {
            if case .success(let data) = self { return data }
            return nil
        }

        var summary: String {
            switch self {
            case .success(let data):
                let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
                let object = json as? [String: Any]
                let kind = json is [Any] ? String(localized: "массив") : String(localized: "ответ")
                let roster = (json as? [[String: Any]]) ?? object?["participants"] as? [[String: Any]]
                let fields = Self.fields(in: object.map { [$0] } ?? [])
                let entryFields = Self.fields(in: roster ?? [])
                let values = ["HTTP 2xx, \(kind)", fields, entryFields.map { String(localized: "поля строк: \($0)") }]
                return values.compactMap { $0 }.joined(separator: " · ")
            case .failure(let message):
                return message
            }
        }

        private static func fields(in objects: [[String: Any]]) -> String? {
            let keys = Set(objects.flatMap(\.keys)).sorted().filter {
                $0.range(of: #"\A[a-zA-Z_][a-zA-Z0-9_]{0,39}\z"#, options: .regularExpression) != nil
            }
            return keys.isEmpty ? nil : keys.prefix(24).joined(separator: ", ")
        }
    }
}

extension ActivityBoxProfileProbe {
    private static func archiveRankingEvidence(_ candidates: Set<ActivityBoxPilotRanking>, race: ActivityBoxRaceSummary,
                                               result: DriverResult, context: Context) async -> Evidence {
        guard !candidates.isEmpty else { return Evidence() }
        var evidence = Evidence(lines: [String(localized: "Сверка с публичным архивом · строк рейтинга по нику \(candidates.count)")])
        let ordered = candidates.sorted { ($0.recordedAt ?? .distantPast, $0.position) < ($1.recordedAt ?? .distantPast, $1.position) }
        for candidate in ordered.prefix(3) {
            let timing = candidate.lapTime.map(ArchiveTime.formatted) ?? String(localized: "нет")
            let kart = ActivityBoxKartRecord.kartNumber(candidate.kart) ?? String(localized: "нет")
            let timestamp = candidate.recordedAt.map { "\($0.formatted(ArchiveTime.displayDate)) \($0.formatted(ArchiveTime.displayClock))" }
            let clock = timestamp ?? String(localized: "нет")
            let id = candidate.pilotID == nil ? String(localized: "нет") : String(localized: "есть")
            evidence.lines.append(String(localized: "Строка рейтинга · \(clock) МСК, круг \(timing), карт \(kart), personId \(id)"))
        }
        guard candidates.count <= 3, let start = race.startedAt,
              let finish = PilotRaceMatch.Finish(result) else { return evidence }
        let lookup = ArchiveRacePilotLookup(track: context.track, startedAt: start, finish: finish)
        do {
            guard let pilot = try await lookup.pilot(in: context.archive) else {
                evidence.lines.append(String(localized: "Сверка с публичным архивом · исходный результат не сопоставился"))
                return evidence
            }
            for candidate in ordered {
                try Task.checkCancellation()
                if let id = candidate.pilotID,
                   let heat = try await context.archive.heat(matching: candidate, for: pilot) {
                    evidence.ids.insert(id)
                    let pilotID = pilot.reference.id
                    evidence.lines.append(String(localized: "Сверка с публичным архивом · профиль \(pilotID), заезд \(heat.id) в \(heat.time) МСК"))
                }
            }
            evidence.lines.append(String(localized: "Сверка с публичным архивом · подтверждённых ID \(evidence.ids.count)"))
        } catch {
            evidence.ids.removeAll()
            evidence.lines.append(String(localized: "Сверка с публичным архивом · запросы не завершены"))
        }
        return evidence
    }

}
