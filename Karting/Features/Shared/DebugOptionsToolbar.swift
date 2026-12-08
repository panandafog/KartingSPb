import SwiftUI
import UIKit

struct DebugOptionsToolbar: ViewModifier {
    let report: (@MainActor () async throws -> String)?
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
                                    loading = true
                                    copied = false
                                    attempt += 1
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
                    UIPasteboard.general.string = text
                    copied = true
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
