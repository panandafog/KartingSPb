import SwiftUI

enum LoadingStyle: String, CaseIterable {
    static let key = "loadingAnimation"
    case shimmer, pulse, track, system

    var title: LocalizedStringKey {
        switch self {
        case .shimmer: "Блик"
        case .pulse: "Пульс"
        case .track: "Трасса"
        case .system: "Системная"
        }
    }
}

// Keep layout and loading tasks mounted even when the request finishes before the first shimmer.
private struct DelayedShimmer: ViewModifier {
    var showsPlaceholderWhileWaiting = false
    @Environment(\.shimmerPhase) private var parentPhase
    @State private var ready = false
    #if DEBUG
    @AppStorage(LoadingStyle.key) private var style = LoadingStyle.shimmer
    #else
    private let style = LoadingStyle.shimmer
    #endif

    func body(content: Content) -> some View {
        let waiting = parentPhase == .waiting || (parentPhase == .unset && style == .shimmer && !ready)
        content
            .opacity(waiting && !showsPlaceholderWhileWaiting ? 0 : 1)
            .accessibilityHidden(waiting)
            .environment(\.shimmerPhase, waiting ? .waiting : .visible)
            .task(id: style) {
                ready = false
                guard parentPhase == .unset, style == .shimmer else { return }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                if !Task.isCancelled { ready = true }
            }
            .onDisappear { ready = false }
    }
}

private enum ShimmerPhase { case unset, waiting, visible }

private extension EnvironmentValues {
    @Entry var shimmerPhase = ShimmerPhase.unset
}

private struct LoadingEffect: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shimmerPhase) private var phase
    @Environment(\.layoutDirection) private var direction
    #if DEBUG
    @AppStorage(LoadingStyle.key) private var style = LoadingStyle.shimmer
    #else
    private let style = LoadingStyle.shimmer
    #endif

    func body(content: Content) -> some View {
        // Replacing a List row's root when the delay ends restarts DelayedShimmer.
        // Keep the timeline mounted and pause it while the placeholder is static.
        let paused = phase == .waiting || reduceMotion || style == .system || style == .track
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: paused)) { context in
            if paused {
                content.opacity(0.65)
            } else {
                let cycle = context.date.timeIntervalSinceReferenceDate / 1.6
                let phase = cycle - floor(cycle)
                if style == .pulse {
                    content.opacity(0.65 + 0.3 * cos(phase * 2 * .pi))
                } else {
                    let center = (direction == .rightToLeft ? 1 - phase : phase) * 2 - 0.5
                    content.mask {
                        LinearGradient(colors: [.black.opacity(0.42), .black, .black.opacity(0.42)],
                                       startPoint: UnitPoint(x: center - 0.38, y: 0.45),
                                       endPoint: UnitPoint(x: center + 0.38, y: 0.55))
                    }
                }
            }
        }
    }
}

extension View {
    fileprivate func placeholderShape() -> some View {
        foregroundStyle(Color.secondary.opacity(0.32))
            .modifier(LoadingEffect())
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    func loadingEffect() -> some View {
        placeholderShape().modifier(DelayedShimmer())
    }
}

struct LoadingIndicator: View {
    let title: LocalizedStringKey
    #if DEBUG
    @AppStorage(LoadingStyle.key) private var style = LoadingStyle.shimmer
    #else
    private let style = LoadingStyle.shimmer
    #endif

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        HStack(spacing: 10) {
            if style == .system {
                ProgressView().controlSize(.small)
            } else if style == .track {
                TrackLoadingMark()
            } else {
                HStack(spacing: 4) {
                    ForEach(0..<3) { _ in Circle().frame(width: 6, height: 6) }
                }
                .foregroundStyle(Color.accentColor)
                .modifier(LoadingEffect())
            }
            Text(title).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .modifier(DelayedShimmer())
    }
}

private struct TrackLoadingMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate / 1.25
            let phase = reduceMotion ? 0.42 : time - floor(time)
            Canvas { canvas, size in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
                let path = Path(roundedRect: rect, cornerRadius: rect.height / 2)
                canvas.stroke(path, with: .color(.secondary.opacity(0.25)), lineWidth: 2)
                let stroke = StrokeStyle(lineWidth: 3, lineCap: .round)
                for end in [phase, phase + 1] where end < 1.24 {
                    canvas.stroke(path.trimmedPath(from: max(0, end - 0.24), to: min(1, end)),
                                  with: .color(.accentColor), style: stroke)
                }
            }
        }
        .frame(width: 38, height: 22)
    }
}

private struct LoadingOverlay: View {
    let title: LocalizedStringKey
    #if DEBUG
    @AppStorage(LoadingStyle.key) private var style = LoadingStyle.shimmer
    #else
    private let style = LoadingStyle.shimmer
    #endif

    var body: some View {
        ZStack {
            Color.clear
            if style == .track || style == .system {
                Group {
                    if style == .track { TrackLoadingMark() } else { ProgressView() }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.regularMaterial, in: Capsule())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .allowsHitTesting(false)
    }
}

/// Each placeholder is a real List row so it shares the content's insets and Dynamic Type sizing.
struct LoadingRows: View {
    enum Kind { case pilot, race, fact, kart }
    let title: LocalizedStringKey
    let kind: Kind
    let count: Int

    init(_ title: LocalizedStringKey, _ kind: Kind, count: Int = 5) {
        self.title = title
        self.kind = kind
        self.count = max(1, min(count, 12))
    }

    var body: some View {
        ForEach(0..<count, id: \.self) { index in
            row(at: index)
                .placeholderShape()
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .overlay {
                    if index == 0 { LoadingOverlay(title: title) }
                }
                .modifier(DelayedShimmer(showsPlaceholderWhileWaiting: kind == .kart))
        }
    }

    @ViewBuilder private func row(at index: Int) -> some View {
        if kind == .kart {
            HStack {
                VStack(spacing: 6) {
                    HStack {
                        bar(.body, fraction: [0.46, 0.38, 0.42][index % 3])
                        bar(.caption, fraction: 1).frame(width: 64)
                    }
                    HStack {
                        bar(.subheadline, fraction: 0.8)
                        bar(.subheadline, fraction: 0.87, alignment: .trailing)
                    }
                }
                Image(systemName: "chevron.right").font(.caption.bold())
            }
        } else {
            HStack(spacing: 12) {
                if kind == .pilot { Circle().frame(width: 36, height: 36) }
                VStack(alignment: .leading, spacing: 4) {
                    bar(.body, fraction: [0.78, 0.56, 0.68, 0.86][index % 4])
                    if kind != .fact { bar(.caption, fraction: 0.45) }
                }
                if kind != .race {
                    bar(.body, fraction: 1).frame(width: 62)
                } else {
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
            }
        }
    }

    private func bar(_ font: Font, fraction: CGFloat, alignment: Alignment = .leading) -> some View {
        Text(verbatim: "0").font(font).hidden()
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { proxy in
                    Capsule().frame(width: proxy.size.width * fraction, height: proxy.size.height * 0.62)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                }
            }
    }
}

struct LoadingChart: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        VStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 9).frame(height: 32)
            HStack(spacing: 12) {
                ForEach(0..<3) { _ in RoundedRectangle(cornerRadius: 8).frame(height: 42) }
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(0..<16) { index in
                    RoundedRectangle(cornerRadius: 5)
                        .frame(height: [70, 93, 82, 108, 88, 123, 116, 140][index % 8])
                }
            }
            .frame(height: 180)
        }
        .placeholderShape()
        .overlay { LoadingOverlay(title: title) }
        .modifier(DelayedShimmer())
    }
}

struct LoadingProfile: View {
    var primo = false

    var body: some View {
        Section {
            ProfileHeader(name: "••••••••••••", subtitle: primo ? nil : "••••••••", waitingForCode: true) { size in
                Circle().frame(width: size, height: size).loadingEffect()
            }
            .redacted(reason: .placeholder)
            .modifier(DelayedShimmer())
            .accessibilityHidden(true)
        }
        Section {
            LoadingChart("Загрузка профиля…")
        } header: {
            Text(primo ? "Мой прогресс" : "Мои лучшие круги")
        }
        Section("Статистика") { LoadingRows("Загрузка профиля…", .fact, count: 4) }
    }
}

#if DEBUG
struct LoadingStyleSettings: View {
    @AppStorage(LoadingStyle.key) private var style = LoadingStyle.shimmer

    var body: some View {
        Form {
            Picker("Анимация загрузки", selection: $style) {
                ForEach(LoadingStyle.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Section("Пример загрузки") {
                LoadingIndicator("Обновление профиля…")
                LoadingRows("Загрузка пилотов…", .pilot, count: 2)
                LoadingChart("Загрузка прогресса…")
            }
        }
        .navigationTitle("Анимация загрузки")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif

struct LoadErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Не удалось загрузить данные", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Повторить", action: retry)
        }
    }
}
