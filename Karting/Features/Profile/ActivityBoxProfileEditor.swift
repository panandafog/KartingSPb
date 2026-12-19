import PhotosUI
import SwiftUI

struct ActivityBoxEditButton: View {
    let track: RaceTrack
    let profile: ActivityBoxProfile
    let onSaved: () async -> Void
    @State private var editing = false

    var body: some View {
        Button("Редактировать профиль", systemImage: "pencil") { editing = true }
            .sheet(isPresented: $editing) {
                ActivityBoxProfileEditor(track: track, profile: profile, onSaved: onSaved)
            }
    }
}

struct ActivityBoxProfileEditor: View {
    let track: RaceTrack
    let profile: ActivityBoxProfile
    let onSaved: () async -> Void
    @Environment(\.appServices) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(PilotLibrary.self) private var library
    @State private var fields: ActivityBoxProfileFields
    @State private var saved: ActivityBoxProfileFields
    @State private var selection: PhotosPickerItem?
    @State private var photo: Data?
    @State private var preparing = false
    @State private var saving = false
    @State private var error: String?

    init(track: RaceTrack, profile: ActivityBoxProfile, onSaved: @escaping () async -> Void) {
        self.track = track
        self.profile = profile
        self.onSaved = onSaved
        let initial = ActivityBoxProfileFields(profile)
        _fields = State(initialValue: initial)
        _saved = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        if let photo, let image = UIImage(data: photo) {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: 112, height: 112).clipShape(Circle())
                        } else {
                            ActivityBoxPortrait(pilot: library.account(on: track), size: 112)
                        }
                        if preparing {
                            ProgressView()
                        } else {
                            PhotosPicker(selection: $selection, matching: .images) {
                                Label("Выбрать фото", systemImage: "photo")
                            }
                            if photo != nil {
                                Button("Отменить выбор фото") {
                                    selection = nil
                                    photo = nil
                                }
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .frame(maxWidth: .infinity)
                }
                Section {
                    TextField("Имя", text: $fields.firstName).textContentType(.givenName)
                    TextField("Фамилия", text: $fields.name).textContentType(.familyName)
                    TextField("Никнейм", text: $fields.alias)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                } header: {
                    Text(track.clubName)
                } footer: {
                    Text("Изменения сохранятся в Activity Box для этого клуба.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(saving)
            .navigationTitle("Редактировать профиль")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Сохранить") { Task { await save() } }
                            .disabled(preparing || (fields.trimmed == saved.trimmed && photo == nil))
                    }
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .task(id: selection) { await loadPhoto() }
    }

    private func loadPhoto() async {
        guard let selection else { return }
        preparing = true
        error = nil
        defer { if !Task.isCancelled { preparing = false } }
        do {
            guard let data = try await selection.loadTransferable(type: Data.self),
                  let jpeg = await Self.squarePhoto(data) else { throw ActivityBoxAccountError.unavailable }
            try Task.checkCancellation()
            photo = jpeg
        } catch {
            if !Task.isCancelled {
                self.selection = nil
                self.error = String(localized: "Не удалось открыть фото. Выберите другое.")
                preparing = false
            }
        }
    }

    nonisolated static func squarePhoto(_ data: Data) async -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let side = min(image.width, image.height)
        let crop = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
        guard let square = image.cropping(to: crop) else { return nil }
        let size = min(640, side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
            .jpegData(withCompressionQuality: 0.9) { context in
                UIColor.white.setFill()
                context.fill(context.format.bounds)
                UIImage(cgImage: square).draw(in: context.format.bounds)
            }
    }

    private func save() async {
        guard !saving, !preparing else { return }
        saving = true
        defer { saving = false }
        error = nil
        let accounts = services.activityBoxAccounts
        var changedName = false
        do {
            if fields.trimmed != saved.trimmed {
                try await accounts.updateProfile(.fields(fields), owner: profile.personId, on: track)
                saved = fields.trimmed
                changedName = true
            }
            if let photo {
                try await accounts.updateProfile(.photo(photo), owner: profile.personId, on: track)
                library.portraitVersions[track] = UUID()
            }
            await onSaved()
            dismiss()
        } catch {
            if changedName {
                self.error = String(localized: "Данные профиля сохранены. Не удалось загрузить фото. Повторите сохранение.")
                await onSaved()
            } else {
                self.error = error.localizedDescription
            }
        }
    }
}
