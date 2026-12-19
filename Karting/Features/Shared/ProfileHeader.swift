import CoreImage.CIFilterBuiltins
import SwiftUI

struct ProfileHeader<Portrait: View>: View {
    let name: String
    var subtitle: String?
    var payload: String?
    var label: LocalizedStringKey = "Гоночная лицензия"
    var expanded: Binding<Bool>?
    @ViewBuilder let portrait: (CGFloat) -> Portrait

    var body: some View {
        VStack(spacing: 4) {
            if let payload, let expanded {
                GeometryReader { proxy in
                    let side = max(0, (proxy.size.width - 18) / 3)
                    HStack(spacing: 18) {
                        portrait(side * 2)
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
