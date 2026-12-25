import KartingCore
import SwiftUI

struct PilotCardView: View {
    let identity: PilotIdentity
    var details: PilotCardDetails?
    var isPersonalProfile = false
    var onMarkedAsMe: (() -> Void)?
    var raceStart: Date?
    @Environment(PilotLibrary.self) private var library
    @Environment(\.archiveAPI) private var api
    @State private var linking: LinkTarget?

    private var archive: Pilot? { identity.archive ?? identity.activityBox.flatMap(library.archivePilot(for:)) }
    private var activityBox: ActivityBoxFavoritePilot? {
        guard let archive = identity.archive else { return identity.activityBox }
        if let linked = library.activityBoxPilot(for: archive.reference) { return linked }
        guard let candidate = identity.activityBox, candidate.track == archive.reference.track,
              library.allowsAutoLink(candidate), library.archivePilot(for: candidate) == nil else { return nil }
        return candidate
    }

    var body: some View {
        let box = api == .activityBox || archive == nil ? activityBox : nil
        Group {
            if !isPersonalProfile, let box, library.isMe(box) {
                AnyView(ActivityBoxProfileView(track: box.track))
            } else {
                PilotDetailsView(archive: archive, box: box, initialDetails: details, raceStart: raceStart,
                                 isPersonalProfile: isPersonalProfile, onMarkedAsMe: onMarkedAsMe)
                    .id(CardKey(archive: archive?.reference, track: box?.track, boxID: box?.id))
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

    private struct CardKey: Hashable {
        let archive: TimingProfileReference?
        let track: RaceTrack?
        let boxID: String?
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

struct PilotPlaceholder: View {
    let name: String?
    let size: CGFloat

    var body: some View {
        if let name, let initial = name.first(where: { $0.isLetter || $0.isNumber }) {
            Text(verbatim: String(initial).uppercased())
                .font(.system(size: size * 0.43, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.accentColor)
                .frame(width: size, height: size)
                .background(Color.accentColor.opacity(0.13), in: Circle())
                .accessibilityHidden(true)
        } else {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: size))
                .foregroundStyle(.tertiary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

struct ActivityBoxPortrait: View {
    let pilot: ActivityBoxFavoritePilot?
    let size: CGFloat
    var fallbackName: String?
    var showsSource = false
    var allowsPreview = false
    @Environment(\.appServices) private var services
    @Environment(PilotLibrary.self) private var library
    @Environment(PortraitCache.self) private var cache
    @State private var portrait: (Request, UIImage)?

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
                    PreviewablePortrait(image: image, size: size)
                } else {
                    thumbnail(image)
                }
                if showsSource { DataSourceNotice(.activityBoxPhoto) }
            } else {
                PilotPlaceholder(name: fallbackName, size: size)
            }
        }
        .task(id: request) {
            guard let request else { portrait = nil; return }
            let key = PortraitCache.Key.activityBox(request.track, request.personID, request.version)
            let accounts = services.activityBoxAccounts
            let loaded = await cache.image(key) {
                guard let data = await accounts.racingPortrait(personID: request.personID, on: request.track),
                      let image = UIImage(data: data) else { return nil }
                return await image.byPreparingForDisplay() ?? image
            }
            guard !Task.isCancelled else { return }
            portrait = loaded.map { (request, $0) }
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
        self.init(identity: pilot.identity, raceStart: raceStart)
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
