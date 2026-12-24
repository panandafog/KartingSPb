import KartingCore
import SwiftUI

struct UserProfileView: View {
    @Environment(PilotLibrary.self) private var library
    @Environment(\.archiveAPI) private var effectiveAPI
    @Environment(\.demo) private var demo
    @Binding var track: RaceTrack
    @Binding var archiveAPI: ArchiveAPI
    let navigationRevision: Int
    @State private var showingPilotSearch = false

    var body: some View {
        ZStack {
            profileNavigation
                .id(track)
                .id(navigationRevision)
        }
        .sheet(isPresented: $showingPilotSearch) { pilotSearch }
    }

    private var profileNavigation: some View {
        NavigationStack {
            Group {
                if effectiveAPI == .activityBox {
                    ActivityBoxProfileView(track: track)
                } else if track == .primo {
                    PrimoProfileView()
                } else if let profile = library.myProfile(on: track) {
                    PilotCardView(archive: profile, isPersonalProfile: true)
                        .id(profile.reference)
                } else if track.usesActivityBox, library.hasActivityBoxSession(on: track) {
                    ActivityBoxProfileView(track: track)
                } else {
                    ContentUnavailableView {
                        Label("Профиль ещё не выбран", systemImage: "person.crop.circle")
                    } description: {
                        Text("Найдите себя по имени, откройте карточку и нажмите «Это я».")
                    } actions: {
                        Button {
                            showingPilotSearch = true
                        } label: {
                            Text("Найти себя")
                                .foregroundStyle(Color(uiColor: .systemBackground))
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .navigationTitle("Профиль")
                }
            }
            .clubPickerInset(track: $track)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if effectiveAPI == .standard && !library.hasActivityBoxSession(on: track) && library.myProfile(on: track) != nil {
                        Button { showingPilotSearch = true } label: {
                            Label("Сменить пилота", systemImage: "person.crop.circle.badge.plus")
                        }
                    }
                    if !demo.active {
                        NavigationLink { APISettingsView(api: $archiveAPI, track: track) } label: {
                            Label("Настройки", systemImage: "gearshape")
                        }
                    }
                }
            }
        }
    }

    private var pilotSearch: some View {
        NavigationStack {
            ArchivedPilotSearchView(track: track, onMarkedAsMe: { showingPilotSearch = false })
            .navigationTitle("Найти себя")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { showingPilotSearch = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    TrackPicker(track: $track)
                }
            }
        }
        .id(track)
    }
}

private struct PrimoProfileView: View {
    @Environment(PrimoSession.self) private var session
    #if DEBUG
    @AppStorage("showsDebugOptions") private var showsDebugOptions = false
    @State private var showingDebugCabinet = false
    #endif
    @State private var error: String?

    var body: some View {
        List {
            switch session.status {
            case .checking:
                LoadingProfile(primo: true)
            case .unavailable(let message):
                LoadErrorView(message: message) { Task { await session.restore() } }
                Button("Закрыть сессию Primo", role: .destructive, action: signOut)
            case .signedOut:
                if session.didExpire {
                    Text("Сессия Primo истекла. Войдите снова.").foregroundStyle(.secondary)
                }
                PrimoSignInButton()
            case .signedIn(let ranking):
                PrimoPersonalResults(nickname: ranking.nickname)
                    .id(ranking.memberID)
                Section {
                    Button("Закрыть сессию Primo", role: .destructive, action: signOut)
                }
            }
            #if DEBUG
            if showsDebugOptions, case .signedIn = session.status {
                Section("Debug") {
                    Button("Веб-кабинет Primo", systemImage: "ladybug") { showingDebugCabinet = true }
                }
            }
            #endif
            if let error {
                Text(error).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Профиль")
        .navigationBarTitleDisplayMode(.inline)
        #if DEBUG
        .sheet(isPresented: $showingDebugCabinet) {
            PrimoDebugCabinet(cookies: session.debugBrowserCookies)
        }
        .onChange(of: showsDebugOptions) { _, enabled in
            if !enabled { showingDebugCabinet = false }
        }
        #endif
    }

    private func signOut() {
        do {
            try session.signOut()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct PrimoSignInButton: View {
    @Environment(\.openPrimoSignIn) private var open

    var body: some View {
        Button("Войти в Primo Karting", systemImage: "person.crop.circle", action: open)
    }
}

@MainActor
@Observable
final class PrimoSignInDraft: Identifiable {
    let id = UUID()
    var login = ""
    var password = ""
    var remember = true
    var error: String?
    var submitting = false
    var trimmedLogin: String { login.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct PrimoSignInView: View {
    @Environment(PrimoSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Bindable var draft: PrimoSignInDraft

    var body: some View {
        Form {
            Section {
                TextField("Почта или никнейм", text: $draft.login)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if DemoLogin.isReserved(draft.login) {
                    DemoSignInFields()
                } else {
                    SecureField("Пароль", text: $draft.password)
                        .textContentType(.password)
                        .privacySensitive()
                    Toggle("Запомнить вход", isOn: $draft.remember)
                }
            }
            .disabled(draft.submitting)
            if !DemoLogin.isReserved(draft.login) {
                if let error = draft.error {
                    Text(error).foregroundStyle(.secondary)
                }
                if draft.submitting {
                    LoadingIndicator("Вход в Primo…")
                } else {
                    Button("Войти") { Task { await signIn() } }
                        .disabled(draft.trimmedLogin.isEmpty || draft.password.isEmpty)
                }
                SignInPrivacySection(isPrimo: true, remember: draft.remember)
            }
            DemoSignInHint()
        }
        .navigationTitle("Войти в Primo Karting")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(draft.submitting)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Закрыть") { dismiss() }.disabled(draft.submitting)
            }
        }
    }

    private func signIn() async {
        guard !draft.submitting, !DemoLogin.isReserved(draft.login) else { return }
        draft.submitting = true
        draft.error = nil
        defer { draft.submitting = false }
        do {
            try await session.signIn(login: draft.trimmedLogin, password: draft.password, remember: draft.remember)
            draft.password = ""
            dismiss()
        } catch {
            draft.error = error.localizedDescription
        }
    }
}

@MainActor
@Observable
final class PrimoSession {
    enum Status {
        case checking, signedOut, unavailable(String), signedIn(PrimoBestTimesClient.Ranking)
    }

    private(set) var status: Status = .checking
    private(set) var didExpire = false
    @ObservationIgnored private let client: PrimoBestTimesClient
    @ObservationIgnored private var account: PrimoBestTimesClient.Account?
    @ObservationIgnored private var remembersLogin = true
    @ObservationIgnored private var credentials: PrimoBestTimesClient.Credentials?
    @ObservationIgnored private(set) var thumbnails = PrimoThumbnails()
    private struct Dashboard {
        var times = TabCache<PrimoBestTimesClient.Selection, PrimoBestTimesClient.Page>(seconds: 300)
        var profile: PrimoMemberProfile?
        var progress: [PrimoProgressSeries]?
        var history: (count: Int, page: PrimoPersonalRacePage)?
    }

    @ObservationIgnored private var dashboard = Dashboard()
    @ObservationIgnored private var mobileCookies = PrimoCookies()
    @ObservationIgnored private var mobileLogin: Task<PrimoCookies, Error>?
    @ObservationIgnored private var restoration: Task<Void, Never>?
    @ObservationIgnored private var recovery: Task<PrimoBestTimesClient.Account, Error>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var generation = 0

    init(client: PrimoBestTimesClient = .init()) { self.client = client }

    #if DEBUG
    var debugBrowserCookies: [HTTPCookie] { account?.cookies.webCookies ?? [] }
    #endif

    func restore() async {
        if let restoration {
            await restoration.value
            return
        }
        switch status {
        case .checking, .unavailable: break
        case .signedOut, .signedIn: return
        }
        let attempt = revision
        status = .checking
        let task = Task {
            await restoreSavedLogin(revision: attempt)
            if revision == attempt { restoration = nil }
        }
        restoration = task
        await task.value
    }

    private func restoreSavedLogin(revision attempt: Int) async {
        do {
            guard let saved = try client.savedLogin() else {
                status = .signedOut
                return
            }
            credentials = saved.credentials
            do {
                guard let cookies = saved.cookies else { throw PrimoAccountError.expired }
                let restored = try await client.restore(cookies: cookies)
                try checkRevision(attempt)
                if let credentials, credentials.memberID != restored.ranking.memberID {
                    throw PrimoAccountError.expired
                }
                try accept(restored, credentials: credentials)
            } catch PrimoAccountError.expired {
                _ = try await reconnect(revision: attempt, generation: generation)
            }
        } catch {
            guard revision == attempt, !Task.isCancelled else { return }
            if case .checking = status { status = .unavailable(error.localizedDescription) }
        }
    }

    func signIn(login: String, password: String, remember: Bool = true) async throws {
        cancelPendingConnections()
        let attempt = revision
        let signedIn = try await client.signIn(login: login, password: password)
        try checkRevision(attempt)
        let credentials = PrimoBestTimesClient.Credentials(login: login, password: password, memberID: signedIn.ranking.memberID)
        if !remember { try client.clear() }
        remembersLogin = remember
        try accept(signedIn, credentials: credentials)
    }

    func signOut() throws {
        try client.clear()
        cancelPendingConnections()
        account = nil
        credentials = nil
        status = .signedOut
        didExpire = false
    }

    func page(selection: PrimoBestTimesClient.Selection, start: Int) async throws -> PrimoBestTimesClient.Page {
        let canCache = start == 1 && selection.search.isEmpty
        if canCache, let page = dashboard.times.value(for: selection) { return page }
        let page = try await withAccount { try await client.page(selection: selection, start: start, account: $0) }
        if canCache { dashboard.times.save(page, for: selection) }
        return page
    }

    var lastProfile: PrimoMemberProfile? { dashboard.profile }
    var lastProgress: [PrimoProgressSeries]? { dashboard.progress }

    func lastHistory(count: Int) -> PrimoPersonalRacePage? {
        dashboard.history?.count == count ? dashboard.history?.page : nil
    }

    func memberProfile(linkedMemberID: String? = nil) async throws -> PrimoMemberProfile {
        let profile = try await withAccount { try await client.memberProfile(account: $0, linkedMemberID: linkedMemberID) }
        if linkedMemberID == nil { dashboard.profile = profile }
        return profile
    }

    func memberCard() async throws -> PrimoMemberCard {
        try await withAccount { try await client.memberCard(account: $0) }
    }

    func portrait(at url: URL) async throws -> Data {
        try await withAccount { try await client.portrait(at: url, cookies: $0.cookies) }
    }

    func mobileProgress() async throws -> [PrimoProgressSeries] {
        let progress = try await withMobileAccount { try await client.mobileProgress(cookies: $0) }
        dashboard.progress = progress
        return progress
    }

    func personalLapDrivers(sessionID: String) async throws -> [PrimoPersonalLapDriver] {
        try await withMobileAccount { try await client.personalLapDrivers(sessionID: sessionID, cookies: $0) }
    }

    func personalLaps(sessionID: String, driver: PrimoPersonalLapDriver) async throws -> [LapResult] {
        try await withMobileAccount { try await client.personalLaps(sessionID: sessionID, driver: driver, cookies: $0) }
    }

    private func withMobileAccount<Value>(_ load: (PrimoCookies) async throws -> (Value, PrimoCookies)) async throws -> Value {
        let attempt = revision
        var cookies = try await mobileSession(revision: attempt)
        try checkRevision(attempt)
        let result: (Value, PrimoCookies)
        do {
            result = try await load(cookies)
        } catch PrimoAccountError.expired {
            try checkRevision(attempt)
            if mobileCookies == cookies { mobileCookies = PrimoCookies() }
            cookies = try await mobileSession(revision: attempt)
            try checkRevision(attempt)
            result = try await load(cookies)
        }
        try checkRevision(attempt)
        if mobileCookies == cookies { mobileCookies = result.1 }
        return result.0
    }

    private func mobileSession(revision attempt: Int) async throws -> PrimoCookies {
        guard let credentials, account != nil else { throw PrimoAccountError.expired }
        if !mobileCookies.isEmpty { return mobileCookies }
        if let mobileLogin { return try await mobileLogin.value }
        let task = Task {
            defer { if revision == attempt { mobileLogin = nil } }
            let cookies = try await client.signInToMobile(using: credentials)
            try checkRevision(attempt)
            mobileCookies = cookies
            return cookies
        }
        mobileLogin = task
        return try await task.value
    }

    func memberHistory(start: Int, count: Int) async throws -> PrimoPersonalRacePage {
        let page = try await withAccount { try await client.memberHistory(account: $0, start: start, count: count) }
        if start == 1 { dashboard.history = (count, page) }
        return page
    }

    func memberStandings(race: PrimoPersonalRace) async throws -> [PrimoPersonalStanding] {
        try await withAccount { try await client.memberStandings(account: $0, race: race) }
    }

    private func withAccount<Value>(
        _ load: (PrimoBestTimesClient.Account) async throws -> (Value, PrimoCookies)
    ) async throws -> Value {
        guard let account else { throw PrimoAccountError.expired }
        let attempt = revision
        let session = generation
        do {
            return try await read(using: account, revision: attempt, generation: session, load)
        } catch PrimoAccountError.expired {
            try checkRevision(attempt)
            let renewed = try await reconnect(revision: attempt, generation: session)
            try checkRevision(attempt)
            return try await read(using: renewed, revision: attempt, generation: generation, load)
        }
    }

    private func read<Value>(
        using account: PrimoBestTimesClient.Account, revision attempt: Int, generation session: Int,
        _ load: (PrimoBestTimesClient.Account) async throws -> (Value, PrimoCookies)
    ) async throws -> Value {
        guard !account.cookies.isEmpty else { throw PrimoAccountError.expired }
        let (value, cookies) = try await load(account)
        try checkRevision(attempt)
        if generation == session, self.account?.cookies == account.cookies, cookies != account.cookies {
            if remembersLogin { try client.save(cookies: cookies, credentials: credentials) }
            self.account?.cookies = cookies
        }
        return value
    }

    private func reconnect(revision attempt: Int, generation session: Int) async throws -> PrimoBestTimesClient.Account {
        try checkRevision(attempt)
        if let recovery { return try await recovery.value }
        if generation != session, let account { return account }
        guard let credentials else {
            try forgetExpiredLogin()
            throw PrimoAccountError.expired
        }
        let task = Task {
            defer { if revision == attempt { recovery = nil } }
            do {
                let renewed = try await client.signIn(login: credentials.login, password: credentials.password)
                try checkRevision(attempt)
                guard renewed.ranking.memberID == credentials.memberID else { throw PrimoAccountError.credentials }
                try accept(renewed, credentials: credentials)
                return renewed
            } catch PrimoAccountError.credentials {
                try checkRevision(attempt)
                try forgetExpiredLogin()
                throw PrimoAccountError.credentials
            }
        }
        recovery = task
        return try await task.value
    }

    private func checkRevision(_ attempt: Int) throws {
        try Task.checkCancellation()
        guard revision == attempt else { throw CancellationError() }
    }

    private func accept(_ account: PrimoBestTimesClient.Account, credentials: PrimoBestTimesClient.Credentials?) throws {
        if remembersLogin { try client.save(cookies: account.cookies, credentials: credentials) }
        self.account = account
        self.credentials = credentials
        generation += 1
        didExpire = false
        status = .signedIn(account.ranking)
    }

    private func forgetExpiredLogin() throws {
        do {
            try signOut()
            didExpire = true
        } catch {
            account = nil
            credentials = nil
            status = .unavailable(error.localizedDescription)
            throw error
        }
    }

    func clearTabCache() { dashboard = Dashboard() }

    private func cancelPendingConnections() {
        clearTabCache()
        revision += 1
        thumbnails.cache.clear()
        thumbnails = PrimoThumbnails()
        mobileCookies = PrimoCookies()
        mobileLogin?.cancel()
        mobileLogin = nil
        restoration?.cancel()
        restoration = nil
        recovery?.cancel()
        recovery = nil
    }
}
