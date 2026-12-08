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
