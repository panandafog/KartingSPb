import KartingCore
import AVFoundation
import SwiftUI
import VisionKit

struct LicenseScanner: View {
    let club: String
    let confirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var available: Bool?
    @State private var payload: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let payload {
                    if LicenseScan(payload) != nil {
                        Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(.green)
                        Text("Войти в Activity Box · \(club)?").font(.headline)
                        Button("Войти") {
                            dismiss()
                            confirm(payload)
                        }.buttonStyle(.borderedProminent)
                    } else {
                        Text("Отсканируйте QR-код входа из меню «…» в профиле.")
                    }
                    Button("Сканировать ещё раз") { self.payload = nil }
                } else if available == true {
                    Text("На телефоне, где вы уже вошли, откройте «Профиль» → «…» → «QR для входа на другом телефоне».")
                    Camera { value in payload = value } failed: { available = false }
                } else if available == false {
                    Text("Камера недоступна. Проверьте разрешение в настройках или войдите по почте.")
                } else {
                    ProgressView()
                }
            }
            .padding()
            .multilineTextAlignment(.center)
            .navigationTitle("Вход по QR-коду")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } } }
            .task {
                guard DataScannerViewController.isSupported else { available = false; return }
                let allowed = await AVCaptureDevice.requestAccess(for: .video)
                available = allowed && DataScannerViewController.isAvailable
            }
        }
    }

    private struct Camera: UIViewControllerRepresentable {
        let scanned: (String) -> Void
        let failed: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(camera: self) }

        func makeUIViewController(context: Context) -> DataScannerViewController {
            let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                    recognizesMultipleItems: false, isHighlightingEnabled: true)
            scanner.delegate = context.coordinator
            Task { @MainActor [weak scanner] in
                do { try scanner?.startScanning() } catch { failed() }
            }
            return scanner
        }

        func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

        static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
            controller.stopScanning()
        }

        @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            let camera: Camera
            init(camera: Camera) { self.camera = camera }

            func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
                guard case .barcode(let barcode) = items.first, let value = barcode.payloadStringValue else { return }
                scanner.stopScanning()
                camera.scanned(value)
            }

            func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
                camera.failed()
            }
        }
    }
}
