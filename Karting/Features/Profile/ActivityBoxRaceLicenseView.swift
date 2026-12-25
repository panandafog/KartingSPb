import KartingCore
import SwiftUI

struct ActivityBoxRaceLicenseView: View {
    let name: String
    let nickname: String?
    let portrait: ActivityBoxFavoritePilot?
    let payload: String
    let signInCode: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.demo) private var demo
    private let portraitSize: CGFloat = 72

    var body: some View {
        NavigationStack {
            ScrollView {
                if demo.active {
                    Text("Демо · Лицензия недействительна").font(.headline).foregroundStyle(.secondary)
                }
                if let image = KartingQRCode.image(for: payload) {
                    licenseCard(image)
                        .padding(.top, portraitSize / 2)
                } else {
                    Text("QR-код лицензии недоступен.").foregroundStyle(.secondary)
                }
            }
            .safeAreaPadding(16)
            .background(Color(uiColor: .systemGroupedBackground))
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
                if let signInCode, scenePhase == .active {
                    Text(verbatim: signInCode)
                        .font(.title3.monospaced())
                        .foregroundStyle(.black)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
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
}

struct PhoneSignInQRView: View {
    let club: String
    let payload: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Label(club, systemImage: "iphone.gen3")
                        .font(.headline)
                    Text("Не показывайте этот код на ресепшене. Он даёт доступ к вашему аккаунту.")
                        .font(.subheadline.weight(.semibold))
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 16))
                    if scenePhase == .active {
                        if let image = KartingQRCode.image(for: payload) {
                            Image(image, scale: 1, label: Text("QR-код входа"))
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .padding(24)
                                .background(.white, in: RoundedRectangle(cornerRadius: 20))
                                .frame(maxWidth: 310)
                                .privacySensitive()
                        } else {
                            Text("Не удалось показать QR-код.")
                        }
                    }
                    Text("На другом телефоне выберите этот клуб и отсканируйте код на экране входа.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("QR-код входа")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { dismiss() }
            }
        }
    }
}
