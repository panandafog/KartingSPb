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
