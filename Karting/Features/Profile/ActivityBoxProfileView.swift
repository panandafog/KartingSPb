import SwiftUI

struct ActivityBoxProfileView: View {
    let track: RaceTrack
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @Environment(\.demo) private var demo
    @FocusState private var focus: Field?
    @Environment(TabSnapshots.self) private var snapshots
    @State private var personalPilot: PersonalPilotPresentation?
    @State private var raceLicenseQR: String?
    @State private var raceLicenseSignInCode: String?
    @State private var showingRaceLicense = false
    @State private var showingSavedProfile = false
    @State private var ready = false
    @State private var loading = false
    @State private var error: String?
    @State private var remember = true
    @State private var email = ""
    @State private var emailWasEdited = false
    @State private var code = ""
    @State private var savedCode: String?
    @State private var savedCodeRejected = false
    @State private var codeRequested = false
    @State private var action: Action?
    @State private var linking: ActivityBoxFavoritePilot?

    var body: some View {
        Group {
            if let personalPilot {
                profile(personalPilot)
            } else if ready {
                signIn
            } else if let error {
                VStack {
                    LoadErrorView(message: error) { action = .reload }
                    Button("Удалить сохранённый вход", role: .destructive) { action = .signOut }
                        .disabled(loading)
                }
            } else {
                List { LoadingProfile() }
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .navigationTitle("Профиль")
        #if DEBUG
        .modifier(DebugOptionsToolbar(report: { await services.activityBoxAccounts.raceLicenseDebugReport(on: track) }))
        #endif
        .refreshTab(id: track, every: 120) {
            if !ready || personalPilot != nil { await loadAccount(allowCache: true) }
        }
        .sheet(item: $linking) { pilot in
            PilotLinkSheet(pilot: pilot, initialSearch: library.legacyProfile(on: track)?.name ?? pilot.name)
        }
        .sheet(isPresented: $showingRaceLicense) {
            if let raceLicenseQR, let personalPilot {
                ActivityBoxRaceLicenseView(
                    name: personalPilot.name,
                    nickname: personalPilot.alias,
                    portrait: library.account(on: track),
                    payload: raceLicenseQR,
                    signInCode: raceLicenseSignInCode
                )
            }
        }
        .task(id: action) { [action] in
            guard let action else { return }
            await perform(action)
            if !Task.isCancelled { self.action = nil }
        }
    }

    private var signIn: some View {
        Form {
            Section {
                TextField(String(localized: "Почта"), text: Binding(get: { email }, set: {
                    if email != $0 {
                        emailWasEdited = true
                        code = ""
                        savedCode = nil
                        savedCodeRejected = false
                        error = nil
                    }
                    email = $0
                }))
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .email)
                    .disabled(codeRequested || loading)
                if DemoLogin.isReserved(email) {
                    DemoSignInFields()
                } else {
                    clubCredentials
                }
            } header: {
                Text("Вход в Activity Box · \(track.name)")
            } footer: {
                if let error {
                    Text(error)
                } else if codeRequested {
                    Text("Введите код из письма Activity Box.")
                } else if savedCode != nil, trimmedCode.lowercased() == savedCode {
                    Text("Подставлен последний успешный код. Он может ещё работать.")
                } else if savedCode != nil {
                    Text("Чтобы войти с новым кодом, запросите письмо.")
                } else if email.isEmpty {
                    Text("Укажите почту, с которой вы входите в Activity Box.")
                }
            }
            if !DemoLogin.isReserved(email) {
                codeActions
                SignInPrivacySection(isPrimo: false, remember: remember)
            }
            DemoSignInHint()
        }
        .task { await fillSuggestedEmail() }
        .task(id: email) { [address = email] in
            guard !address.isEmpty, !DemoLogin.isReserved(address) else { return }
            let remembered = await services.activityBoxAccounts.savedSignInCode(for: address, on: track)
            guard !Task.isCancelled, email == address, !codeRequested else { return }
            savedCode = remembered
            if code.isEmpty { code = remembered ?? "" }
        }
    }

    @ViewBuilder private var clubCredentials: some View {
        if codeRequested || savedCode != nil {
            SecureField(String(localized: "Код из письма"), text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .code)
                .disabled(loading)
                .privacySensitive()
                .onSubmit { if canConfirm { action = .confirm } }
        }
        Toggle("Запомнить вход", isOn: $remember).disabled(loading)
        if loading {
            LoadingIndicator("Вход в Activity Box…")
        } else if canConfirm {
            Button("Войти") { action = .confirm }
                .buttonStyle(.borderedProminent)
        }
    }

    private var codeActions: some View {
        Section {
            if codeRequested {
                Button("Отправить код ещё раз") { action = .requestCode }
                Button("Изменить почту") {
                    codeRequested = false
                    code = savedCode ?? ""
                    error = nil
                    focus = .email
                }
            } else if savedCode != nil {
                Button("Получить новый код") { action = .requestCode }
            } else {
                Button("Получить код") { action = .requestCode }
                    .disabled(email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if savedCode != nil {
                Button("Забыть сохранённый код", role: .destructive) { action = .forgetCode }
            }
        }
        .disabled(loading)
    }

    private func fillSuggestedEmail() async {
        guard email.isEmpty, !emailWasEdited, !codeRequested,
              let suggestion = await services.activityBoxAccounts.suggestedSignInEmail(for: track),
              !Task.isCancelled, email.isEmpty, !emailWasEdited, !codeRequested else { return }
        email = suggestion
    }
}

extension ActivityBoxProfileView {
    private func profile(_ pilot: PersonalPilotPresentation) -> some View {
        List {
            Section {
                ProfileHeader(name: pilot.name, subtitle: pilot.alias, payload: raceLicenseQR, waitingForCode: raceLicenseQR == nil && loading,
                              expanded: $showingRaceLicense) { size in
                    ActivityBoxPortrait(pilot: library.account(on: track), size: size, fallbackName: pilot.name, allowsPreview: true)
                }
            }
            Section {
                DataSourceNotice(showingSavedProfile ? .onDevice : .activityBoxProfile)
                if raceLicenseQR == nil && !loading {
                    Text("Activity Box пока не вернул QR-код лицензии.").font(.footnote).foregroundStyle(.secondary)
                }
                if showingSavedProfile && !loading {
                    Text("Показан сохранённый профиль").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if showingSavedProfile && loading && pilot.races.isEmpty {
                Section("Мои лучшие круги") { LoadingChart("Обновление профиля…") }
            }
            ActivityBoxProfileHistory(track: track, pilot: pilot, saved: showingSavedProfile)
            if showingSavedProfile && loading && !pilot.races.isEmpty {
                Section { LoadingIndicator("Обновление профиля…") }
            }
            if pilot.historyUnavailable && !loading {
                Button("Повторить загрузку заездов") { action = .reload }
            }
            ActivityBoxClubLinks(track: track, memberships: pilot.memberships, saved: showingSavedProfile)
            linkedProfile
            Section {
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                if demo.active {
                    Button("Выйти из деморежима", action: demo.toggle)
                } else {
                    Button("Выйти из Activity Box", role: .destructive) { action = .signOut }
                        .disabled(loading)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let profile = pilot.editableProfile, !showingSavedProfile {
                ToolbarItem(placement: .topBarLeading) {
                    ActivityBoxEditButton(track: track, profile: profile, onSaved: { await loadAccount() })
                        .labelStyle(.iconOnly)
                        .disabled(loading)
                }
            }
        }
        .refreshable { await loadAccount() }
    }

    @ViewBuilder private var linkedProfile: some View {
        if let pilot = library.account(on: track) {
            Section("Связанный профиль") {
                if let archive = library.archivePilot(for: pilot) {
                    NavigationLink(archive.displayName) {
                        AnyView(PilotCardView(identity: PilotIdentity(archive: archive, activityBox: pilot),
                                               isPersonalProfile: true))
                    }
                } else {
                    Button("Связать с публичным профилем") { linking = pilot }
                }
            }
        }
    }

    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canConfirm: Bool {
        !loading && !trimmedCode.isEmpty && (codeRequested || (!savedCodeRejected && trimmedCode.lowercased() == savedCode))
    }
}

extension ActivityBoxProfileView {
    private func loadAccount(allowCache: Bool = false) async {
        guard !loading, !Task.isCancelled else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let accounts = services.activityBoxAccounts
            if allowCache, personalPilot == nil {
                if let profile = snapshots.boxProfiles[track], profile.personId == library.account(on: track)?.id {
                    let preview = ActivityBoxAccount(profile: profile, races: [], historyUnavailable: true,
                                                     raceLicenseQR: nil, raceLicenseSignInCode: nil)
                    personalPilot = PersonalPilotPresentation(account: withSavedHistory(preview))
                    showingSavedProfile = true
                }
                if let cached = try? await accounts.cachedAccount(on: track) {
                    try Task.checkCancellation()
                    applyAccount(withSavedHistory(cached))
                    showingSavedProfile = true
                }
            }
            try await refreshAccount(using: accounts)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func perform(_ action: Action) async {
        if action == .reload {
            await loadAccount()
            return
        }
        guard !loading, !Task.isCancelled, action == .signOut || !DemoLogin.isReserved(email) else { return }
        loading = true
        error = nil
        defer { loading = false }
        let usesSavedCode = action == .confirm && !codeRequested
        let device: ActivityBoxDeviceKind = UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .phone
        do {
            let accounts = services.activityBoxAccounts
            switch action {
            case .requestCode:
                try await accounts.requestCode(email: email, device: device, on: track)
                codeRequested = true
                savedCodeRejected = false
                code = ""
                focus = .code
            case .confirm:
                if usesSavedCode {
                    try await accounts.signIn(withSavedCode: trimmedCode, email: email, device: device, on: track, remember: remember)
                } else {
                    try await accounts.confirm(code: trimmedCode, on: track, remember: remember)
                }
                code = ""
                savedCode = nil
                savedCodeRejected = false
                codeRequested = false
                focus = nil
                ready = false
                library.setActivityBoxAccount(nil, on: track)
                library.setActivityBoxSession(true, on: track)
                try await refreshAccount(using: accounts)
            case .forgetCode:
                try await accounts.forgetSignInCode(for: email, on: track)
                if trimmedCode.lowercased() == savedCode { code = "" }
                savedCode = nil
                savedCodeRejected = false
            case .signOut:
                try await accounts.signOut(on: track)
                applyAccount(nil)
                email = ""
                emailWasEdited = false
                code = ""
                savedCode = nil
                savedCodeRejected = false
                codeRequested = false
                ready = true
            case .reload:
                break
            }
        } catch {
            if usesSavedCode, case .invalidCode? = error as? ActivityBoxAccountError {
                savedCodeRejected = true
            }
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func withSavedHistory(_ account: ActivityBoxAccount) -> ActivityBoxAccount {
        guard account.historyUnavailable,
              let races = snapshots.savedRaces(on: track, personID: account.profile.personId) else { return account }
        return ActivityBoxAccount(profile: account.profile, races: races, historyUnavailable: true,
                                  raceLicenseQR: account.raceLicenseQR, raceLicenseSignInCode: account.raceLicenseSignInCode)
    }

    private func refreshAccount(using accounts: any ActivityBoxAccounts) async throws {
        let loaded = try await accounts.account(on: track)
        try Task.checkCancellation()
        if let loaded, !loaded.historyUnavailable {
            snapshots.history[track] = (loaded.profile.personId, loaded.races)
        }
        applyAccount(loaded.map(withSavedHistory))
        ready = true
        await linkExistingProfile(using: loaded)
    }

    private func applyAccount(_ account: ActivityBoxAccount?) {
        snapshots.boxProfiles[track] = account?.profile
        if account == nil { snapshots.history[track] = nil }
        personalPilot = account.map { PersonalPilotPresentation(account: $0) }
        if raceLicenseQR != account?.raceLicenseQR { showingRaceLicense = false }
        raceLicenseQR = account?.raceLicenseQR
        raceLicenseSignInCode = account?.raceLicenseSignInCode
        showingSavedProfile = false
        library.setActivityBoxAccount(account?.profile, on: track)
    }

    private func linkExistingProfile(using account: ActivityBoxAccount?) async {
        guard let account, account.races.count >= 2, let pilot = library.account(on: track), library.allowsAutoLink(pilot),
              let candidate = library.legacyProfile(on: track), library.archivePilot(for: pilot) == nil,
              library.activityBoxPilot(for: candidate.reference) == nil,
              let archive = try? await services.pilots.profile(candidate.reference, period: .day),
              !Task.isCancelled, library.isMe(pilot), library.allowsAutoLink(pilot),
              PilotRaceMatch.confirmsIdentity(personal: account.races, archive: archive.results) else { return }
        library.link(candidate, with: pilot)
    }

    private enum Field { case email, code }
    private enum Action: Equatable { case requestCode, confirm, forgetCode, signOut, reload }
}

private struct ActivityBoxRaceLicenseView: View {
    let name: String
    let nickname: String?
    let portrait: ActivityBoxFavoritePilot?
    let payload: String
    let signInCode: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsCode = false
    @Environment(\.demo) private var demo
    private let portraitSize: CGFloat = 72

    var body: some View {
        NavigationStack {
            ScrollView {
                if demo.active {
                    Text("Демо · Лицензия недействительна").font(.headline).foregroundStyle(.secondary)
                }
                if let image = qrImage {
                    licenseCard(image)
                        .padding(.top, portraitSize / 2)
                } else {
                    Text("QR-код лицензии недоступен.").foregroundStyle(.secondary)
                }
            }
            .safeAreaPadding(16)
            .background(Color(uiColor: .systemGroupedBackground))
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { showsCode = false }
            }
            .task(id: showsCode) {
                guard showsCode else { return }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                showsCode = false
            }
            .navigationTitle("Гоночная лицензия")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }

    private func licenseCard(_ image: CGImage) -> some View {
        VStack(spacing: 24) {
            VStack(spacing: 4) {
                Text(name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if let nickname {
                    Text(verbatim: "\"\(nickname)\"")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                }
            }
            .foregroundStyle(.black)

            VStack(spacing: 16) {
                Image(image, scale: 1, label: Text("QR-код лицензии"))
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                if let signInCode {
                    if showsCode && scenePhase == .active {
                        Text(verbatim: signInCode)
                            .font(.title3.monospaced())
                            .foregroundStyle(.black)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }
                    Button {
                        showsCode.toggle()
                    } label: {
                        if showsCode {
                            Label("Скрыть код входа", systemImage: "eye.slash")
                        } else {
                            Label("Показать код входа", systemImage: "eye")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.black)
                }
            }
        }
        .padding(.top, portraitSize / 2 + 16)
        .padding([.horizontal, .bottom], 24)
        .frame(maxWidth: 340)
        .background(.white, in: RoundedRectangle(cornerRadius: 22))
        .overlay(alignment: .top) {
            ActivityBoxPortrait(pilot: portrait, size: portraitSize)
                .background(Color(uiColor: .systemGray5), in: Circle())
                .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                .offset(y: -portraitSize / 2)
        }
        .privacySensitive()
        .frame(maxWidth: .infinity)
    }

    private var qrImage: CGImage? { KartingQRCode.image(for: payload) }
}
