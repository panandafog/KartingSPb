import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DebugOptionsToolbar: ViewModifier {
    let report: (@MainActor () async throws -> String)?
    var allowsSaving = false
    @State private var saving = false
    @State private var document: DebugText?
    @State private var exporting = false
    @AppStorage("showsDebugOptions") private var showsDebugOptions = false
    @State private var attempt = 0
    @State private var loading = false
    @State private var copied = false
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .toolbar {
                if showsDebugOptions, report != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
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
                          defaultFilename: "Driver-Display.txt") { result in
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
                guard showsDebugOptions, loading, let report else { return }
                do {
                    let text = try await report()
                    guard !Task.isCancelled, showsDebugOptions else { return }
                    if saving {
                        document = DebugText(text: text)
                        exporting = true
                    } else {
                        UIPasteboard.general.string = text
                        copied = true
                    }
                } catch {
                    guard !Task.isCancelled, showsDebugOptions else { return }
                    failure = error.localizedDescription
                }
                loading = false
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

    private func reset() {
        loading = false
        copied = false
        failure = nil
    }
}

private struct DebugText: FileDocument {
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
