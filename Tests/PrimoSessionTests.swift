import Foundation
import KartingCore
import Testing
import os
@testable import Karting

struct PrimoSessionTests {
    private class PrimoFixture: URLProtocol, @unchecked Sendable {
        static let linkedReads = OSAllocatedUnfairLock(initialState: 0)
        static let attempts = OSAllocatedUnfairLock(initialState: [String: Int]())
        var reconnectStatus: Int? { nil }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!
            var status = 200
            var headers = ["Set-Cookie": "session=\(url.lastPathComponent); Path=/; Secure", "Content-Type": "image/png"]
            let text: String
            switch url.lastPathComponent {
            case "request_login.php":
                status = reconnectStatus ?? 200
                text = reconnectStatus == nil ? "ok" : "<h1>Service Unavailable</h1>"
            case "results.php":
                text = reconnectStatus == nil ? "var results_config = {\nmember_log_id: 1,\nmember_log_name: \"Rider\",\ncount: 10\n};" : "not_log"
            case "expired.php": text = " not_log\n"
            case "outage.php", "limited.php", "post.php", "backoff.php", "member.php":
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "member" }?.value ?? ""
                if id == "321" { Self.linkedReads.withLock { $0 += 1 } }
                if id == "322" || url.lastPathComponent != "member.php" {
                    let count = Self.attempts.withLock {
                        $0[url.lastPathComponent, default: 0] += 1
                        return $0[url.lastPathComponent]
                    }
                    if id != "322" || count == 1 { status = url.lastPathComponent == "limited.php" ? 429 : 503 }
                    if url.lastPathComponent == "backoff.php" { headers["Retry-After"] = "120" }
                }
                text = "var member_config = {\nmember_id: \(id),\nown_profile: true\n};"
            case "photo.php": text = "image"
            default: text = ""
            }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private final class PrimoStorage: ActivityBoxTrackStorage {
        private struct State {
            var count = 0
            var unavailable = false
            var data: [RaceTrack: Data] = [:]
        }
        private let state = OSAllocatedUnfairLock(initialState: State())
        var writes: Int { state.withLock { $0.count } }
        func failWrites(_ value: Bool) { state.withLock { $0.unavailable = value } }
        func load(for track: RaceTrack) -> Data? { state.withLock { $0.data[track] } }
        func remove(for track: RaceTrack) { state.withLock { $0.data[track] = nil } }
        func save(_ data: Data, for track: RaceTrack) throws {
            try state.withLock {
                $0.count += 1
                if $0.unavailable { throw PrimoAccountError.storage }
                $0.data[track] = data
            }
        }
    }

    private final class MaintenanceFixture: PrimoFixture, @unchecked Sendable {
        override var reconnectStatus: Int? { 503 }
    }

    private final class GatewayFixture: PrimoFixture, @unchecked Sendable {
        override var reconnectStatus: Int? { 200 }
    }

    private func primoClient(_ keychain: any ActivityBoxTrackStorage, fixture: PrimoFixture.Type = PrimoFixture.self) -> PrimoBestTimesClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [fixture]
        config.httpCookieStorage = nil
        return PrimoBestTimesClient(http: .init(session: URLSession(configuration: config)), keychain: keychain)
    }

    @Test(arguments: [503, 200]) @MainActor
    func maintenanceDuringPrimoReconnectPreservesCredentials(status: Int) async throws {
        let keychain = PrimoStorage()
        let client = primoClient(keychain)
        try await PrimoSession(client: client).signIn(login: "rider", password: "fixture")
        let saved = try #require(keychain.load(for: .primo))
        let fixture: PrimoFixture.Type = status == 503 ? MaintenanceFixture.self : GatewayFixture.self
        let session = PrimoSession(client: primoClient(keychain, fixture: fixture))
        await session.restore()
        #expect(keychain.load(for: .primo) == saved)
        #expect(!session.didExpire)
        guard case .unavailable = session.status else { Issue.record("Expected a transient outage"); return }
        let reopened = PrimoSession(client: client)
        await reopened.restore()
        guard case .signedIn = reopened.status else { Issue.record("Could not recover account"); return }
    }

    @Test @MainActor
    func unreadablePrimoLoginRemainsAvailableForRetry() async throws {
        let keychain = PrimoStorage()
        let payload = Data("invalid".utf8)
        try keychain.save(payload, for: .primo)
        let session = PrimoSession(client: primoClient(keychain))
        await session.restore()
        #expect(keychain.load(for: .primo) == payload)
        guard case .unavailable = session.status else { Issue.record("Expected a recoverable storage error"); return }
    }

    @Test @MainActor
    func primoRetriesCookieUpdatesWithoutDroppingAPortraitOrRewritingEveryRead() async throws {
        let keychain = PrimoStorage()
        let client = primoClient(keychain)
        try await PrimoSession(client: client).signIn(login: "rider", password: "fixture")
        let oldData = keychain.load(for: .primo)
        keychain.failWrites(true)
        let session = PrimoSession(client: client)
        await session.restore()
        guard case .signedIn = session.status else { Issue.record("Should not rewrite an unchanged session"); return }
        #expect(keychain.writes == 1)
        let photo = PrimoBestTimesClient.cabinet.appendingPathComponent("photo.php")
        let image = try await session.portrait(at: photo)
        #expect(image == Data("image".utf8))
        #expect(keychain.writes == 2 && keychain.load(for: .primo) == oldData)
        keychain.failWrites(false)
        _ = try await session.portrait(at: photo)
        _ = try await session.portrait(at: photo)
        #expect(keychain.writes == 3 && keychain.load(for: .primo) != oldData)
        keychain.failWrites(true)
        await #expect(throws: PrimoAccountError.storage) {
            try await session.signIn(login: "other", password: "fixture")
        }
        #expect(try client.savedLogin()?.credentials?.login == "rider")
    }

    @Test @MainActor
    func primoRecognizesAnExpiredCabinetBeforeParsingTheBody() async throws {
        let client = primoClient(PrimoStorage())
        let url = PrimoBestTimesClient.cabinet.appendingPathComponent("expired.php")
        await #expect(throws: PrimoAccountError.expired) {
            _ = try await client.request(url, cookies: .init())
        }
    }

    @Test @MainActor
    func primoRetriesOneTemporaryProfileFailureButRespectsBackoffAndNeverRepeatsPosts() async throws {
        let client = primoClient(PrimoStorage())
        let session = PrimoSession(client: client)
        try await session.signIn(login: "rider", password: "fixture")
        PrimoFixture.attempts.withLock { $0.removeAll() }
        _ = try await session.memberProfile(linkedMemberID: "322")
        #expect(PrimoFixture.attempts.withLock { $0["member.php"] } == 2)
        for path in ["limited.php", "backoff.php", "post.php", "outage.php"] {
            let form = path == "post.php" ? ["sample": "value"] : nil
            await #expect(throws: HTTPResponseError.self) {
                _ = try await client.request(PrimoBestTimesClient.cabinet.appendingPathComponent(path),
                                             cookies: .init(), form: form, referer: PrimoBestTimesClient.cabinet, retry: true)
            }
            #expect(PrimoFixture.attempts.withLock { $0[path] } == (path == "outage.php" ? 2 : 1))
        }
    }

    @Test @MainActor
    func primoSharesInFlightMemberRequestsOnlyUntilTheyComplete() async throws {
        let session = PrimoSession(client: primoClient(PrimoStorage()))
        try await session.signIn(login: "rider", password: "fixture")
        let before = PrimoFixture.linkedReads.withLock { $0 }
        async let first = session.memberProfile(linkedMemberID: "321")
        async let second = session.memberProfile(linkedMemberID: "321")
        _ = try await (first, second)
        #expect(PrimoFixture.linkedReads.withLock { $0 } == before + 1)
        #expect(session.lastProfile == nil)
        #expect(session.profilePreview(linkedMemberID: "321") != nil)
        #expect(session.profilePreview(linkedMemberID: "123") == nil)
        _ = try await session.memberProfile(linkedMemberID: "321")
        #expect(PrimoFixture.linkedReads.withLock { $0 } == before + 2)
        _ = try await session.memberProfile()
        #expect(session.lastProfile != nil)
        try session.signOut()
        #expect(session.lastProfile == nil)
        #expect(session.profilePreview(linkedMemberID: "321") == nil)
    }

    @Test @MainActor
    func primoCardRefreshesOnEachPresentationAndRejectsLateResponses() async {
        let card = PrimoCardState()
        func fixture(_ code: String) -> PrimoMemberCard {
            PrimoCabinet.parseMemberCard("<div class=\"status_card__qr\"><canvas data-code=\"\(code)\"></canvas></div>")
        }
        await card.load { fixture("preview") }
        #expect(card.payload == "preview")
        card.expanded = true
        #expect(card.loading && card.payload == nil)
        await card.load { fixture("fresh") }
        #expect(card.payload == "fresh" && !card.loading)
        card.expanded = false
        card.expanded = true
        #expect(card.loading && card.payload == nil)
        await card.load { throw URLError(.notConnectedToInternet) }
        #expect(card.failed && card.payload == nil)
        card.refresh()
        await card.load { fixture("") }
        #expect(card.failed && card.payload == nil)
        card.refresh()
        await card.load {
            card.refresh()
            await card.load { fixture("latest") }
            return fixture("late")
        }
        #expect(card.payload == "latest" && !card.failed)
    }

    @Test @MainActor
    func primoTemporarySessionDoesNotPersistRenewedCookies() async throws {
        let keychain = PrimoStorage()
        let client = primoClient(keychain)
        let watch = WatchRaceCache(storage: PrimoStorage())
        let session = PrimoSession(client: client, watchCache: watch)
        try await session.signIn(login: "rider", password: "fixture", remember: true)
        #expect(watch.read(.primo)?.pilot.nickname == "Rider")
        try session.signOut()
        #expect(watch.read(.primo) == nil)
        try await session.signIn(login: "rider", password: "fixture", remember: true)
        #expect(try client.savedLogin()?.credentials?.login == "rider")
        try await session.signIn(login: "rider", password: "fixture", remember: false)
        #expect(watch.read(.primo) == nil)
        _ = try await session.portrait(at: PrimoBestTimesClient.cabinet.appendingPathComponent("photo.php"))
        #expect(try client.savedLogin() == nil)
        guard case .signedIn = session.status else { Issue.record("Missing Primo session"); return }
        let reopened = PrimoSession(client: client)
        await reopened.restore()
        guard case .signedOut = reopened.status else { Issue.record("Unexpected saved Primo login"); return }
        try session.signOut()
        guard case .signedOut = session.status else { Issue.record("Unexpected active Primo session"); return }
    }
}
