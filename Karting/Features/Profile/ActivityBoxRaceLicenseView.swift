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
    @State private var transfer = false
    @Environment(\.demo) private var demo
    private let portraitSize: CGFloat = 72

    var body: some View {
        NavigationStack {
            ScrollView {
                if demo.active {
                    Text("Демо · Лицензия недействительна").font(.headline).foregroundStyle(.secondary)
                }
                if let image = qrImage {
                    licenseCard(image)
                        .padding(.top, portraitSize / 2)
                } else {
                    Text("QR-код лицензии недоступен.").foregroundStyle(.secondary)
                }
            }
            .safeAreaPadding(16)
            .background(Color(uiColor: .systemGroupedBackground))
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { transfer = false }
            }
            .navigationTitle(transfer ? Text("QR-код входа") : Text("Гоночная лицензия"))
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
                if let signInCode {
                    if scenePhase == .active {
                        Text(verbatim: signInCode)
                            .font(.title3.monospaced())
                            .foregroundStyle(.black)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }
                    if transferPayload != nil {
                        Button { transfer.toggle() } label: {
                            if transfer { Text("Вернуться к лицензии") } else { Text("QR-код входа") }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.blue)
                    }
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

    private var transferPayload: String? {
        signInCode.flatMap { LicenseScan.transferPayload(license: payload, code: $0) }
    }

    private var qrImage: CGImage? { KartingQRCode.image(for: transfer ? transferPayload ?? payload : payload) }
}
