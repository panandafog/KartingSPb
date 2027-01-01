import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DebugOptionsToolbar: ViewModifier {
    let report: (@MainActor () async throws -> String)?
    var allowsSaving = false
    var filename = "Driver-Display.txt"
    var primaryAction: Button<Label<Text, Image>>?
    @State private var saving = false
    @State private var document: DebugText?
    @State private var exporting = false
    @Environment(DebugOptions.self) private var diagnostics: DebugOptions?
    private var showsDebugOptions: Bool { diagnostics?.enabled == true }
    @State private var attempt = 0
    @State private var loading = false
    @State private var copied = false
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .toolbar {
                if primaryAction != nil || (showsDebugOptions && report != nil) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            primaryAction
                            if showsDebugOptions, report != nil {
                                Menu("Debug", systemImage: "ladybug") {
                                    Button("Copy debug info", systemImage: "doc.on.doc") {
                                        saving = false
                                        loading = true
                                        copied = false
                                        attempt += 1
                                    }
                                    if allowsSaving {
                                        Button("Сохранить диагностику", systemImage: "square.and.arrow.down") {
                                            saving = true
                                            loading = true
                                            copied = false
                                            attempt += 1
                                        }
                                    }
                                }
                            }
                        } label: {
                            if loading {
                                ProgressView()
                                    .controlSize(.small)
                                    .accessibilityLabel(String(localized: "Сбор диагностических данных"))
                            } else {
                                Label("Параметры экрана", systemImage: "ellipsis.circle")
                            }
                        }
                        .disabled(loading)
                    }
                }
            }
            .fileExporter(isPresented: $exporting, document: document, contentType: .plainText,
                          defaultFilename: filename) { result in
                if case .failure(let error) = result { failure = error.localizedDescription }
                document = nil
            }
            .overlay(alignment: .top) {
                if copied {
                    Text("Debug info copied")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
            }
            .task(id: showsDebugOptions ? attempt : 0) {
                await exportReport()
            }
            .task(id: copied) {
                guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
                copied = false
            }
            .onChange(of: showsDebugOptions) { _, enabled in
                if !enabled { reset() }
            }
            .onDisappear(perform: reset)
            .alert("Сбой копирования", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }

    private func exportReport() async {
        guard showsDebugOptions, loading, let report else { return }
        do {
            let text = try await DebugText.sanitized(report())
            guard !Task.isCancelled, showsDebugOptions else { return }
            if saving {
                document = DebugText(text: text)
                exporting = true
            } else {
                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]],
                                              options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(300)])
                copied = true
            }
        } catch {
            guard !Task.isCancelled, showsDebugOptions else { return }
            failure = error.localizedDescription
        }
        loading = false
    }

    private func reset() {
        loading = false
        copied = false
        failure = nil
    }
}

struct DebugText: FileDocument {
    static func sanitized(_ report: String) -> String {
        report.replacingOccurrences(of: #"(?i)[^\s@]+@[^\s@]+\.[^\s@]+"#, with: "[email]", options: .regularExpression)
            .replacingOccurrences(of: #"(?im)\b(authorization|cookie|set-cookie|password|token|loginCode|passcode|secret)\s*[:=][^\r\n]*"#,
                                  with: "$1: [redacted]", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(?:https?|wss?)://\S+"#, with: "[url]", options: .regularExpression)
    }

    static var readableContentTypes: [UTType] { [.plainText] }
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let value = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        text = value
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
