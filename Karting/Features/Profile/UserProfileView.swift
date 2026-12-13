import SwiftUI

struct UserProfileView: View {
    @Environment(PilotLibrary.self) private var library
    @Environment(\.archiveAPI) private var effectiveAPI
    @Binding var track: RaceTrack
    @Binding var archiveAPI: ArchiveAPI
    @Binding var showsDataSources: Bool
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
                    NavigationLink {
                        APISettingsView(api: $archiveAPI, showsDataSources: $showsDataSources)
                    } label: {
                        Label("Настройки", systemImage: "gearshape")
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
    @AppStorage("showsDebugOptions") private var showsDebugOptions = false
    @State private var showingDebugCabinet = false
    @State private var error: String?

    var body: some View {
        List {
            switch session.status {
            case .checking:
                LoadingIndicator("Проверка сессии Primo…")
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
            if showsDebugOptions, case .signedIn = session.status {
                Section("Debug") {
                    Button("Веб-кабинет Primo", systemImage: "ladybug") { showingDebugCabinet = true }
                }
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Профиль")
        .sheet(isPresented: $showingDebugCabinet) {
            PrimoDebugCabinet(cookies: session.debugBrowserCookies)
        }
        .onChange(of: showsDebugOptions) { _, enabled in
            if !enabled { showingDebugCabinet = false }
        }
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
                SecureField("Пароль", text: $draft.password)
                    .textContentType(.password)
                    .privacySensitive()
            }
            .disabled(draft.submitting)

            if let error = draft.error {
                Text(error).foregroundStyle(.secondary)
            }
            if draft.submitting {
                LoadingIndicator("Вход в Primo…")
            } else {
                Button("Войти") { Task { await signIn() } }
                    .disabled(draft.trimmedLogin.isEmpty || draft.password.isEmpty)
            }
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
        guard !draft.submitting else { return }
        draft.submitting = true
        draft.error = nil
        defer { draft.submitting = false }
        do {
            try await session.signIn(login: draft.trimmedLogin, password: draft.password)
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
    @ObservationIgnored private let client = PrimoBestTimesClient()
    @ObservationIgnored private var account: PrimoBestTimesClient.Account?
    @ObservationIgnored private var revision = 0

    var debugBrowserCookies: [HTTPCookie] { account?.cookies.webCookies ?? [] }

    func restore() async {
        switch status {
        case .checking, .unavailable: break
        case .signedOut, .signedIn: return
        }
        revision += 1
        let attempt = revision
        status = .checking
        do {
            let restored = try await client.restore()
            try Task.checkCancellation()
            guard revision == attempt else { return }
            if let restored {
                try accept(restored)
            } else {
                status = .signedOut
            }
        } catch PrimoAccountError.expired {
            if revision == attempt, !Task.isCancelled { expire() }
        } catch {
            if revision == attempt, !Task.isCancelled { status = .unavailable(error.localizedDescription) }
        }
    }

    func signIn(login: String, password: String) async throws {
        revision += 1
        let attempt = revision
        let signedIn = try await client.signIn(login: login, password: password)
        try Task.checkCancellation()
        guard revision == attempt else { throw CancellationError() }
        try accept(signedIn)
    }

    func signOut() throws {
        try client.clear()
        revision += 1
        account = nil
        status = .signedOut
        didExpire = false
    }

    func page(selection: PrimoBestTimesClient.Selection, start: Int) async throws -> PrimoBestTimesClient.Page {
        try await withAccount { try await client.page(selection: selection, start: start, account: $0) }
    }

    func memberProfile() async throws -> PrimoMemberProfile {
        try await withAccount { try await client.memberProfile(account: $0) }
    }

    func memberHistory(start: Int, count: Int) async throws -> PrimoPersonalRacePage {
        try await withAccount { try await client.memberHistory(account: $0, start: start, count: count) }
    }

    func memberStandings(race: PrimoPersonalRace) async throws -> [PrimoPersonalStanding] {
        try await withAccount { try await client.memberStandings(account: $0, race: race) }
    }

    private func withAccount<Value>(
        _ load: (PrimoBestTimesClient.Account) async throws -> (Value, PrimoCookies)
    ) async throws -> Value {
        guard let account else { throw PrimoAccountError.expired }
        let attempt = revision
        do {
            guard !account.cookies.isEmpty else { throw PrimoAccountError.expired }
            let (value, cookies) = try await load(account)
            try Task.checkCancellation()
            guard revision == attempt else { throw CancellationError() }
            if self.account?.cookies == account.cookies, cookies != account.cookies {
                try client.save(cookies)
                self.account?.cookies = cookies
            }
            return value
        } catch PrimoAccountError.expired {
            if revision == attempt, !Task.isCancelled { expire() }
            throw PrimoAccountError.expired
        }
    }

    private func accept(_ account: PrimoBestTimesClient.Account) throws {
        try client.save(account.cookies)
        self.account = account
        didExpire = false
        status = .signedIn(account.ranking)
    }

    private func expire() {
        account = nil
        didExpire = true
        do {
            try signOut()
            didExpire = true
        } catch {
            revision += 1
            status = .unavailable(error.localizedDescription)
        }
    }
}
