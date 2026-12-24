import KartingCore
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
            guard let key else { portrait = nil; return }
            let thumbnails = session.thumbnails
            if let image = thumbnails.cache.cached(.primo(key.member, key.finish)) {
                portrait = (key, image)
                return
            }
            // Delay only cache misses so scrolling past a pilot doesn't start a lookup.
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil,
                  let image = await thumbnails.thumbnail(session: session, memberID: key.member, finish: key.finish),
                  !Task.isCancelled, thumbnails === session.thumbnails else { return }
            portrait = (key, image)
        }
    }
}

/// Scoped to the current app session or Primo login. Only successfully decoded photos are retained.
@MainActor @Observable
final class PortraitCache {
    enum Key: Hashable {
        case activityBox(RaceTrack, String, UUID?)
        case primo(String?, PilotRaceMatch.Finish?)
        case original(URL)
    }

    private struct Entry {
        let image: UIImage
        let expires: ContinuousClock.Instant
        let cost: Int
        var used: ContinuousClock.Instant
    }

    private let lifetime: Duration
    private let budget: Int
    @ObservationIgnored private var entries: [Key: Entry] = [:]
    @ObservationIgnored private var pending: [Key: Task<UIImage?, Never>] = [:]

    init(lifetime: Duration = .seconds(300), budget: Int = 12 * 1024 * 1024) {
        self.lifetime = lifetime
        self.budget = budget
    }

    func cached(_ key: Key) -> UIImage? {
        guard let entry = entries[key] else { return nil }
        guard entry.expires > .now else {
            entries[key] = nil
            return nil
        }
        entries[key]?.used = .now
        return entry.image
    }

    func image(_ key: Key, load: @escaping @MainActor () async throws -> UIImage?) async -> UIImage? {
        if let hit = cached(key) { return hit }
        if let task = pending[key] { return await task.value }
        guard !Task.isCancelled else { return nil }
        // A disappearing row must not cancel a request shared with another screen.
        let task = Task<UIImage?, Never> {
            guard !Task.isCancelled, let image = try? await load(), !Task.isCancelled else { return nil }
            return image
        }
        pending[key] = task
        let result = await task.value
        guard !task.isCancelled else { return nil }
        pending[key] = nil
        if let result { store(result, for: key) }
        return result
    }

    private func store(_ image: UIImage, for key: Key) {
        guard let pixels = image.cgImage else { return }
        let cost = pixels.bytesPerRow * pixels.height
        guard cost <= budget else { return }
        let now = ContinuousClock.now
        entries = entries.filter { $0.value.expires > now }
        var total = entries.values.reduce(cost) { $0 + $1.cost }
        while entries.count >= 128 || total > budget {
            guard let oldest = entries.min(by: { $0.value.used < $1.value.used }) else { break }
            total -= oldest.value.cost
            entries[oldest.key] = nil
        }
        entries[key] = Entry(image: image, expires: now.advanced(by: lifetime), cost: cost, used: now)
    }

    func clear() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
        entries.removeAll()
    }
}

@MainActor
final class PrimoThumbnails {
    let cache = PortraitCache()

    func original(session: PrimoSession, url: URL) async -> UIImage? {
        await cache.image(.original(url)) {
            guard session.thumbnails === self else { return nil }
            let data = try await session.portrait(at: url)
            guard session.thumbnails === self, let image = UIImage(data: data) else { return nil }
            if max(image.size.width, image.size.height) > 1024 {
                return await image.byPreparingThumbnail(ofSize: CGSize(width: 1024, height: 1024))
            }
            return await image.byPreparingForDisplay() ?? image
        }
    }

    func thumbnail(session: PrimoSession, memberID: String?, finish: PilotRaceMatch.Finish?) async -> UIImage? {
        await cache.image(.primo(memberID, finish)) {
            guard session.thumbnails === self, case .signedIn(let ranking) = session.status else { return nil }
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
            try Task.checkCancellation()
            let own = ranking.memberID == id
            let profile = try await session.memberProfile(linkedMemberID: own ? nil : id)
            if let finish, !profile.confirms(finish) { return nil }
            if let image = self.cache.cached(.primo(id, nil)) { return image }
            var url = profile.portrait
            if own, url == nil { url = try await session.memberCard().portrait }
            guard let url, let image = await self.original(session: session, url: url) else { return nil }
            return await image.byPreparingThumbnail(ofSize: CGSize(width: 128, height: 128)) ?? image
        }
    }
}
