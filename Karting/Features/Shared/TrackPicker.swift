import KartingCore
import SwiftUI

extension View {
    func clubPickerInset(track: Binding<RaceTrack>) -> some View {
        safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
            TrackPicker(track: track, showsFullName: true)
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 8)
        }
    }
}

struct TrackPicker: View {
    @Environment(\.demo) private var demo
    @Binding var track: RaceTrack
    var showsFullName = false

    var body: some View {
        if demo.active {
            Button(action: demo.toggle) {
                Label("Демо · Выйти", systemImage: "xmark.circle.fill")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(.regularMaterial, in: Capsule())
            }
        } else if showsFullName {
            if #available(iOS 26.0, *) {
                menu.buttonStyle(.plain)
                    .glassEffect(.regular.interactive())
            } else {
                menu.buttonStyle(.plain)
                    .background(.regularMaterial, in: Capsule())
            }
        } else {
            menu
        }
    }

    private var menu: some View {
        Menu {
            Picker("Трасса", selection: $track) {
                ForEach(RaceTrack.allCases, id: \.self) { track in
                    Text(showsFullName ? track.clubName : track.name).tag(track)
                }
            }
        } label: {
            if showsFullName {
                Text(track.clubName)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
            } else {
                Label(track.name, systemImage: "flag.checkered")
                    .labelStyle(.titleAndIcon)
            }
        }
        .menuIndicator(showsFullName ? .hidden : .automatic)
        .accessibilityLabel(String(localized: "Трасса"))
        .accessibilityValue(showsFullName ? track.clubName : track.name)
        .accessibilityIdentifier("track-picker")
    }
}
