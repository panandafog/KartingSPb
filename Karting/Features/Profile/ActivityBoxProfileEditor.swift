import KartingCore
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
    @Environment(\.demo) private var demo
    let track: RaceTrack
    let profile: ActivityBoxProfile
    let onSaved: () async -> Void
    @Environment(\.appServices) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(PilotLibrary.self) private var library
    @State private var fields: ActivityBoxProfileFields
    @State private var saved: ActivityBoxProfileFields
    @State private var selection: PhotosPickerItem?
    @State private var photo: ProfileCrop?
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
                        if let photo {
                            PhotoCropView(crop: photo)
                                .id(ObjectIdentifier(photo))
                                .aspectRatio(1, contentMode: .fit)
                                .frame(maxWidth: 340)
                                .overlay {
                                    Rectangle().strokeBorder(.white, lineWidth: 2)
                                        .shadow(radius: 2)
                                        .allowsHitTesting(false)
                                }
                            Text("Перемещайте и масштабируйте фото двумя пальцами.")
                                .font(.footnote).foregroundStyle(.secondary)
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
                    Text(demo.clubName(for: track))
                } footer: {
                    if demo.active {
                        Text("Изменения видны только в деморежиме и удалятся при выходе.")
                    } else {
                        Text("Изменения сохранятся в Activity Box для этого клуба.")
                    }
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
                  let image = await Self.thumbnail(data) else { throw ActivityBoxAccountError.unavailable }
            try Task.checkCancellation()
            photo = ProfileCrop(image: image)
        } catch {
            if !Task.isCancelled {
                self.selection = nil
                self.error = String(localized: "Не удалось открыть фото. Выберите другое.")
                preparing = false
            }
        }
    }

    nonisolated private static func thumbnail(_ data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated static func squarePhoto(_ data: Data) async -> Data? {
        guard let image = await thumbnail(data) else { return nil }
        return await encode(image, crop: ProfileCrop.centered(in: image))
    }

    nonisolated private static func encode(_ image: CGImage, crop: CGRect) async -> Data? {
        let side = min(image.width, image.height, max(1, Int(crop.width.rounded())))
        let x = min(image.width - side, max(0, Int(crop.minX.rounded())))
        let y = min(image.height - side, max(0, Int(crop.minY.rounded())))
        guard let square = image.cropping(to: CGRect(x: x, y: y, width: side, height: side)) else { return nil }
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
                guard let jpeg = await Self.encode(photo.image, crop: photo.rect) else { throw ActivityBoxAccountError.unavailable }
                try await accounts.updateProfile(.photo(jpeg), owner: profile.personId, on: track)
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

final class ProfileCrop {
    let image: CGImage
    var rect: CGRect

    init(image: CGImage) {
        self.image = image
        rect = Self.centered(in: image)
    }

    nonisolated static func centered(in image: CGImage) -> CGRect {
        let side = min(image.width, image.height)
        return CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
    }
}

struct PhotoCropView: UIViewRepresentable {
    let crop: ProfileCrop

    func makeUIView(context: Context) -> CropScrollView { CropScrollView(crop: crop) }
    func updateUIView(_ uiView: CropScrollView, context: Context) {}

    final class CropScrollView: UIScrollView, UIScrollViewDelegate {
        private let crop: ProfileCrop
        private let photo: UIImageView
        private var viewport: CGSize = .zero
        private var resizing = false

        init(crop: ProfileCrop) {
            self.crop = crop
            photo = UIImageView(image: UIImage(cgImage: crop.image))
            super.init(frame: .zero)
            addSubview(photo)
            delegate = self
            bounces = false
            bouncesZoom = false
            contentInsetAdjustmentBehavior = .never
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != viewport, !bounds.isEmpty else { return }
            resizing = true
            defer { resizing = false }
            viewport = bounds.size
            let rect = crop.rect
            let minimum = max(bounds.width / photo.bounds.width, bounds.height / photo.bounds.height)
            maximumZoomScale = minimum * 8
            minimumZoomScale = minimum
            zoomScale = bounds.width / rect.width
            contentSize = photo.frame.size
            contentOffset = CGPoint(x: rect.minX * zoomScale, y: rect.minY * zoomScale)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
        func scrollViewDidScroll(_ scrollView: UIScrollView) { recordCrop() }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { recordCrop() }

        private func recordCrop() {
            guard !resizing, viewport == bounds.size, !bounds.isEmpty else { return }
            crop.rect = convert(bounds, to: photo)
        }
    }
}
