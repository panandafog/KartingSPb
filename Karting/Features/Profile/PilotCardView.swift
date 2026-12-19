import SwiftUI

struct PilotCardView: View {
    let identity: PilotIdentity
    var details: PilotCardDetails?
    var isPersonalProfile = false
    var onMarkedAsMe: (() -> Void)?
    var initialSource: ArchiveAPI?
    var raceStart: Date?
    @Environment(PilotLibrary.self) private var library
    @Environment(\.archiveAPI) private var api
    @State private var displayedSource: ArchiveAPI?
    @State private var linking: LinkTarget?

    private var archive: Pilot? { identity.archive ?? identity.activityBox.flatMap(library.archivePilot(for:)) }
    private var activityBox: ActivityBoxFavoritePilot? {
        if let archive = identity.archive { return library.activityBoxPilot(for: archive.reference) }
        return identity.activityBox
    }

    var body: some View {
        Group {
            if let activityBox, archive == nil || (displayedSource ?? initialSource ?? api) == .activityBox {
                if library.isMe(activityBox) {
                    AnyView(ActivityBoxProfileView(track: activityBox.track))
                } else {
                    ActivityBoxPilotDetailsView(pilot: activityBox, initialDetails: details, raceStart: raceStart, onUnavailable: {
                        if displayedSource == nil, archive != nil { displayedSource = .standard }
                    })
                    .id(PilotIdentity(archive: nil, activityBox: activityBox).id)
                }
            } else if let archive {
                AnyView(TimingProfileView(
                    reference: archive.reference, knownPilot: archive, isPersonalProfile: isPersonalProfile,
                    onMarkedAsMe: onMarkedAsMe, onUnavailable: {
                        if displayedSource == nil, activityBox != nil { displayedSource = .activityBox }
                    }
                ))
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                let favorite = archive.map { library.isFavorite($0.reference) } ?? activityBox.map(library.isFavorite) ?? false
                Button {
                    if let archive {
                        library.toggleFavorite(archive)
                    } else if let activityBox {
                        library.toggleFavorite(activityBox)
                    }
                } label: {
                    Label(favorite ? String(localized: "Убрать из избранного") : String(localized: "В избранное"),
                          systemImage: favorite ? "star.fill" : "star")
                }
            }
            if let activityBox, activityBox.track.usesActivityBox {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if archive != nil {
                            Button("Данные Activity Box") { displayedSource = .activityBox }
                            Button("Данные публичного архива") { displayedSource = .standard }
                            Button("Разъединить профили", role: .destructive) { library.unlink(activityBox) }
                        } else {
                            Button("Связать с публичным профилем") { linking = .activityBox(activityBox) }
                        }
                    } label: {
                        Label("Связанные профили", systemImage: "link")
                    }
                }
            } else if let archive, archive.reference.track.usesActivityBox {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { linking = .archive(archive) } label: {
                        Label("Связать с профилем Activity Box", systemImage: "link")
                    }
                }
            }
        }
        .sheet(item: $linking) { target in
            switch target {
            case .activityBox(let pilot): PilotLinkSheet(pilot: pilot, initialSearch: pilot.name)
            case .archive(let archive): ActivityBoxPilotLinkSheet(archive: archive)
            }
        }
    }

    private enum LinkTarget: Identifiable {
        case archive(Pilot)
        case activityBox(ActivityBoxFavoritePilot)

        var id: String {
            switch self {
            case .archive(let pilot): PilotIdentity(archive: pilot, activityBox: nil).id
            case .activityBox(let pilot): PilotIdentity(archive: nil, activityBox: pilot).id
            }
        }
    }
}

private struct ActivityBoxPilotLinkSheet: View {
    let archive: Pilot
    @Environment(PilotLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var conflict = false

    var body: some View {
        NavigationStack {
            ActivityBoxPilotDirectoryView(track: archive.reference.track, initialSearch: archive.nickname ?? archive.name ?? "", onSelectPilot: link)
                .navigationTitle("Связать с Activity Box")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
                }
                .alert("Профиль уже связан", isPresented: $conflict) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Сначала разъедините существующую пару профилей.")
                }
        }
    }

    private func link(_ pilot: ActivityBoxFavoritePilot) {
        if library.link(archive, with: pilot) {
            dismiss()
        } else {
            conflict = true
        }
    }
}

extension PilotCardView {
    init(archive: Pilot, isPersonalProfile: Bool = false, onMarkedAsMe: (() -> Void)? = nil) {
        self.init(identity: PilotIdentity(archive: archive, activityBox: nil), isPersonalProfile: isPersonalProfile, onMarkedAsMe: onMarkedAsMe)
    }
}

struct ActivityBoxPortrait: View {
    let pilot: ActivityBoxFavoritePilot?
    let size: CGFloat
    var showsSource = false
    var allowsPreview = false
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @State private var portrait: (Request, UIImage)?
    @State private var showingPreview = false

    private struct Request: Equatable {
        let track: RaceTrack
        let personID: String
        let version: UUID?
    }

    var body: some View {
        let request = pilot.flatMap { pilot in
            guard library.hasActivityBoxSession(on: pilot.track) else { return nil as Request? }
            let version = library.isMe(pilot) ? library.portraitVersions[pilot.track] : nil
            return Request(track: pilot.track, personID: pilot.id, version: version)
        }
        VStack(alignment: .leading, spacing: 4) {
            if let (loaded, image) = portrait, loaded == request {
                if allowsPreview {
                    Button {
                        showingPreview = true
                    } label: {
                        thumbnail(image)
                    }
                    .buttonStyle(.plain)
                    .fullScreenCover(isPresented: $showingPreview) {
                        NavigationStack {
                            ZStack {
                                Color.black.ignoresSafeArea()
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .accessibilityLabel(String(localized: "Фото пилота"))
                            }
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Закрыть", systemImage: "xmark") { showingPreview = false }
                                }
                            }
                        }
                        .preferredColorScheme(.dark)
                    }
                } else {
                    thumbnail(image)
                }
                if showsSource { DataSourceNotice(.activityBoxPhoto) }
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: size))
                    .foregroundStyle(.tertiary)
                    .frame(width: size, height: size)
                    .accessibilityHidden(true)
            }
        }
        .task(id: request) {
            portrait = nil
            guard let request, let data = await services.activityBoxAccounts.racingPortrait(personID: request.personID, on: request.track),
                  !Task.isCancelled, let image = UIImage(data: data) else { return }
            portrait = (request, image)
        }
    }

    private func thumbnail(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .contentShape(Circle())
            .accessibilityLabel(String(localized: "Фото пилота"))
    }
}

struct PilotResultHeader: View {
    let pilot: PilotPresentation
    let allowsSearch: Bool
    var raceStart: Date?
    @Environment(\.openPersonalProfile) private var openPersonalProfile

    var body: some View {
        let name = pilot.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if pilot.isMe, let openPersonalProfile {
            Button {
                openPersonalProfile(pilot.track)
            } label: {
                label(String(localized: "Мой профиль"))
            }
        } else if pilot.canOpenProfile {
            NavigationLink {
                AnyView(PilotCardView(pilot: pilot, raceStart: raceStart))
            } label: {
                label(String(localized: "Профиль пилота"))
            }
        } else if allowsSearch, !name.isEmpty, name != "Без имени", name != "-", name != "—" {
            NavigationLink {
                AnyView(ActivityBoxPilotDirectoryView(track: pilot.track, initialSearch: name, raceStart: raceStart))
            } label: {
                label(String(localized: "Найти профиль пилота"))
            }
        } else {
            label(nil)
        }
    }

    private func label(_ action: String?) -> some View {
        PilotHeading(name: pilot.name.localizedDriverName, subtitle: action, portrait: pilot.identity.activityBox, portraitSize: 44)
    }
}

struct PilotHeading: View {
    let name: String
    var subtitle: String?
    let portrait: ActivityBoxFavoritePilot?
    let portraitSize: CGFloat
    var allowsPortraitPreview = false

    var body: some View {
        HStack(spacing: 12) {
            ActivityBoxPortrait(pilot: portrait, size: portraitSize, showsSource: true, allowsPreview: allowsPortraitPreview)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
            }
        }
    }
}

extension PilotCardView {
    init(pilot: PilotPresentation, raceStart: Date? = nil) {
        self.init(identity: pilot.identity, initialSource: pilot.preferredSource, raceStart: raceStart)
    }
}

struct PilotLinkSheet: View {
    let pilot: ActivityBoxFavoritePilot
    let initialSearch: String
    @Environment(PilotLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var conflict = false

    var body: some View {
        NavigationStack {
            ArchivedPilotSearchView(track: pilot.track, initialSearch: initialSearch, onSelectPilot: link)
                .navigationTitle("Связать с публичным профилем")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }
                    }
                }
                .alert("Профиль уже связан", isPresented: $conflict) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Сначала разъедините существующую пару профилей.")
                }
        }
    }

    private func link(_ archive: Pilot) {
        if library.link(archive, with: pilot) {
            dismiss()
        } else {
            conflict = true
        }
    }
}

struct ActivityBoxPilotDetailsView: View {
    let pilot: ActivityBoxFavoritePilot
    var initialDetails: PilotCardDetails?
    var raceStart: Date?
    var onUnavailable: (() -> Void)?
    var selectionTitle = String(localized: "Связать этот профиль")
    var onSelect: (() -> Void)?
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @State private var loaded: PilotCardDetails?
    @State private var message: String?
    @State private var retry = 0

    private var details: PilotCardDetails? { initialDetails ?? loaded }

    var body: some View {
        List {
            if let onSelect {
                Section { Button(selectionTitle, action: onSelect) }
            }
            Section {
                DataSourceNotice(sources: details?.sources ?? [.onDevice])
                PilotHeading(name: details?.pilot.name ?? pilot.name, portrait: pilot, portraitSize: 64, allowsPortraitPreview: true)
                LabeledContent("ID Activity Box", value: pilot.id).textSelection(.enabled)
                if let details, details.kind == .directory {
                    factRows(details.facts)
                }
            }
            if let details {
                if details.kind == .ranking {
                    Section("Рекорд Activity Box") {
                        DataSourceNotice(.activityBoxRanking)
                        factRows(details.facts)
                    }
                }
                if !details.periodResults.isEmpty {
                    Section(details.kind == .ranking ? String(localized: "Результаты по периодам") : String(localized: "Рекорды по периодам")) {
                        DataSourceNotice(.activityBoxRanking)
                        factRows(details.periodResults)
                    }
                }
                if onSelect == nil, let archive = library.archivePilot(for: pilot) {
                    PilotArchiveHistorySection(pilot: archive)
                }
                if !details.victories.isEmpty {
                    Section("Победы в ваших заездах") {
                        DataSourceNotice(.activityBoxHistory)
                        ForEach(details.victories) { race in
                            RaceLink(item: .personal(race, on: pilot.track, showsPersonalResult: false))
                        }
                    }
                }
                if !details.appearances.isEmpty {
                    Section("Заезды из ваших протоколов") {
                        DataSourceNotice(.activityBoxProtocol)
                        ForEach(details.appearances) { race in
                            RaceLink(item: .personal(race, on: pilot.track, showsPersonalResult: false))
                        }
                    }
                }
            } else if let message {
                Text(message).foregroundStyle(.secondary)
                NavigationLink(String(localized: "Искать по заездам")) {
                    AnyView(ActivityBoxPilotDirectoryView(track: pilot.track, initialSearch: pilot.name, raceStart: raceStart))
                }
                Button("Обновить") { retry += 1 }
            } else {
                LoadingIndicator("Загрузка карточки…")
            }
        }
        .navigationTitle(details?.pilot.name ?? pilot.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            if initialDetails == nil { await load() }
        }
        .task(id: details?.pilot.id) {
            if onSelect == nil { await details?.linkPublicProfile(using: services, library: library) }
        }
    }

    private func factRows(_ facts: [ResultFact]) -> some View {
        ForEach(facts) { fact in
            LabeledContent(fact.localizedLabel, value: fact.localizedValue).monospacedDigit()
        }
    }

    private func load() async {
        message = nil
        do {
            let result = try await PilotCardDetails.load(pilot, using: services.activityBoxAccounts)
            try Task.checkCancellation()
            switch result {
            case .ready(let details):
                loaded = details
            case .unavailable(let reason):
                message = reason
                onUnavailable?()
            }
        } catch {
            if !Task.isCancelled {
                message = String(localized: "Не удалось загрузить каталог Activity Box.")
                onUnavailable?()
            }
        }
    }
}
