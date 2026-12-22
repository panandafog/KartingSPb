import CoreImage.CIFilterBuiltins
import SwiftUI

struct ProfileHeader<Portrait: View>: View {
    let name: String
    var subtitle: String?
    var payload: String?
    var waitingForCode = false
    var label: LocalizedStringKey = "Гоночная лицензия"
    var expanded: Binding<Bool>?
    @ViewBuilder let portrait: (CGFloat) -> Portrait

    var body: some View {
        VStack(spacing: 4) {
            if waitingForCode || (payload != nil && expanded != nil) {
                GeometryReader { proxy in
                    let side = max(0, (proxy.size.width - 18) / 3)
                    HStack(spacing: 18) {
                        portrait(side * 2)
                        if waitingForCode {
                            RoundedRectangle(cornerRadius: 14)
                                .frame(width: side * 0.9, height: side * 0.9)
                                .frame(width: side)
                                .loadingEffect()
                        } else if let payload, let expanded {
                            Button { expanded.wrappedValue = true } label: {
                                VStack(spacing: 6) {
                                    ProfileCode(payload: payload)
                                        .id(payload)
                                        .padding(side * 0.081)
                                        .frame(width: side * 0.9, height: side * 0.9)
                                        .background(.white, in: RoundedRectangle(cornerRadius: 14))
                                    Text(label)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .lineLimit(2)
                                        .minimumScaleFactor(0.8)
                                }
                                .frame(width: side)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(label))
                            .privacySensitive()
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                .aspectRatio(1.5, contentMode: .fit)
                .frame(maxWidth: 330)
            } else {
                portrait(180).padding(.bottom, 8)
            }
            Text(verbatim: name).font(.title2.bold())
            if let subtitle {
                Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 0, trailing: 12))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

private struct ProfileCode: View {
    let payload: String
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).interpolation(.none).resizable()
            } else {
                Image(systemName: "qrcode").foregroundStyle(.black)
            }
        }
        .accessibilityHidden(true)
        .task { if image == nil { image = KartingQRCode.image(for: payload) } }
    }
}

enum KartingQRCode {
    static func image(for payload: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        guard let output = filter.outputImage else { return nil }
        // Draw only the dark modules so the card supplies one continuous white background.
        let ink = CIFilter.falseColor()
        ink.inputImage = output
        ink.color0 = .black
        ink.color1 = .clear
        guard let code = ink.outputImage else { return nil }
        return CIContext().createCGImage(code, from: code.extent)
    }
}

struct PreviewablePortrait: View {
    let image: UIImage
    let size: CGFloat
    @State private var showingPreview = false

    var body: some View {
        Button { showingPreview = true } label: {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .contentShape(Circle())
                .accessibilityLabel(String(localized: "Фото пилота"))
        }
        .buttonStyle(.plain)
        .fullScreenCover(isPresented: $showingPreview) {
            NavigationStack {
                ZoomablePhoto(image: image)
                    .ignoresSafeArea()
                    .background(Color.black.ignoresSafeArea())
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Закрыть", systemImage: "xmark") { showingPreview = false }
                        }
                    }
            }
            .preferredColorScheme(.dark)
        }
    }
}

private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> PhotoScrollView {
        PhotoScrollView(image: image)
    }

    func updateUIView(_ view: PhotoScrollView, context: Context) {
        if view.photo.image !== image {
            view.photo.image = image
            view.setZoomScale(1, animated: false)
        }
    }

    final class PhotoScrollView: UIScrollView, UIScrollViewDelegate {
        let photo = UIImageView()
        private var viewport: CGSize = .zero

        init(image: UIImage) {
            super.init(frame: .zero)
            photo.image = image
            photo.contentMode = .scaleAspectFit
            photo.isAccessibilityElement = true
            photo.accessibilityLabel = String(localized: "Фото пилота")
            addSubview(photo)
            delegate = self
            maximumZoomScale = 5
            contentInsetAdjustmentBehavior = .never
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != viewport, !bounds.isEmpty, let image = photo.image else { return }
            viewport = bounds.size
            zoomScale = 1
            let scale = min(viewport.width / image.size.width, viewport.height / image.size.height)
            photo.frame = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
            contentSize = photo.bounds.size
            centerPhoto()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPhoto() }

        private func centerPhoto() {
            let horizontal = max(0, (bounds.width - photo.frame.width) / 2)
            let vertical = max(0, (bounds.height - photo.frame.height) / 2)
            contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        }

        @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1 {
                setZoomScale(1, animated: true)
            } else {
                let point = tap.location(in: photo)
                let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
                zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                width: size.width, height: size.height), animated: true)
            }
        }
    }
}

struct PrimoPortraitVisible: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct PrimoMemberPortrait: View {
    @Environment(PrimoSession.self) private var session
    let name: String
    var memberID: String?
    var finish: PilotRaceMatch.Finish?
    var isMe = false
    var isSelected = true
    var size: CGFloat = 32
    @State private var portrait: (request: Request, image: UIImage)?

    private struct Request: Equatable {
        let owner: String
        let member: String?
        let finish: PilotRaceMatch.Finish?
    }

    private var request: Request? {
        guard isSelected, case .signedIn(let ranking) = session.status else { return nil }
        let id = isMe ? ranking.memberID : memberID
        guard id != nil || finish != nil else { return nil }
        return Request(owner: ranking.memberID, member: id, finish: finish)
    }

    var body: some View {
        let key = request
        Group {
            if let portrait, portrait.request == key {
                Image(uiImage: portrait.image).resizable().scaledToFill()
                    .preference(key: PrimoPortraitVisible.self, value: true)
                    .frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
            } else {
                PilotPlaceholder(name: name, size: size)
            }
        }
        .task(id: key) {
            guard let key, portrait?.request != key else { return }
            // Avoid requests for rows scrolled past quickly.
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil,
                  let image = try? await session.thumbnail(memberID: key.member, finish: key.finish), !Task.isCancelled else { return }
            portrait = (key, image)
        }
    }
}

@MainActor
final class PrimoThumbnails {
    private let portraits = NSCache<NSString, UIImage>()

    init() { portraits.countLimit = 96 }

    func thumbnail(session: PrimoSession, memberID: String?, finish: PilotRaceMatch.Finish? = nil) async throws -> UIImage? {
        guard case .signedIn(let ranking) = session.status else { return nil }
        let id: String
        if let memberID {
            id = memberID
        } else if let finish {
            var selection = PrimoBestTimesClient.Selection(ranking)
            selection.search = finish.name
            let page = try await session.page(selection: selection, start: 1)
            guard let match = page.uniqueMember(named: finish.name) else { return nil }
            id = match
        } else {
            return nil
        }
        let key = id as NSString
        if finish == nil, let image = portraits.object(forKey: key) { return image }
        let own = ranking.memberID == id
        let profile = try await session.memberProfile(linkedMemberID: own ? nil : id)
        if let finish, !profile.confirms(finish) { return nil }
        if let image = portraits.object(forKey: key) { return image }
        var url = profile.portrait
        if own, url == nil { url = try await session.memberCard().portrait }
        guard let url else { return nil }
        let data = try await session.portrait(at: url)
        guard let image = UIImage(data: data) else { return nil }
        let thumbnail = await image.byPreparingThumbnail(ofSize: CGSize(width: 128, height: 128)) ?? image
        try Task.checkCancellation()
        guard session.thumbnails === self else { return nil }
        portraits.setObject(thumbnail, forKey: key)
        return thumbnail
    }
}
