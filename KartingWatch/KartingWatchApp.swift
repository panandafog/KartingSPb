import SwiftUI
import WidgetKit

@main
struct KartingWatchApp: App {
    var body: some Scene {
        WindowGroup { EngineerDashboard() }
    }
}

private let raceAccent = Color(red: 247 / 255, green: 130 / 255, blue: 27 / 255)

private struct EngineerDashboard: View {
    @Environment(\.scenePhase) private var phase
    @State private var phone = PhoneConnection()
    @ScaledMetric(relativeTo: .footnote) private var regularReadoutHeight = 115.0

    var body: some View {
        // Only the readout scrolls. A new lap or a longer status can't displace the control.
        VStack(spacing: 4) {
            GeometryReader { area in
                // Use spare space below the clock on short displays and at larger text sizes.
                let compact = area.size.height < regularReadoutHeight
                let extra = compact ? min(12, max(0, area.safeAreaInsets.top - 28)) : 0
                ScrollView {
                    readout(compact: compact)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: area.size.height + extra)
                }
                .scrollBounceBehavior(.basedOnSize)
                .clipped()
                .contentShape(Rectangle())
                .padding(.top, -extra)
            }
            controls
                .padding(.horizontal, 8)
        }
        .padding(.bottom, 12)
        .ignoresSafeArea(.container, edges: .bottom)
        .multilineTextAlignment(.center)
        // The dashboard is the only destination. Opening a card must never start audio.
        .onOpenURL { url in
            if url.scheme == "kartingspb", url.host == "live" { phone.refresh() }
        }
        .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in phone.refresh() }
        .task(id: phase) {
            if phase == .active { await phone.follow() }
        }
        .task(id: phase == .active ? phone.controlsExpireAt : nil) {
            if phase == .active, let deadline = phone.controlsExpireAt { await phone.checkFreshness(at: deadline) }
        }
    }

    @ViewBuilder private func readout(compact: Bool) -> some View {
        if phone.disconnected {
            VStack(spacing: compact ? 2 : 5) {
                if phone.unconfirmed { commandWarning }
                if phone.needsUnlock {
                    Label("Разблокируйте iPhone", systemImage: "lock")
                } else if phone.missingCompanion {
                    Label("Установите или обновите приложение на iPhone", systemImage: "iphone")
                } else {
                    Label("Нет связи с iPhone", systemImage: "iphone.slash")
                    if phone.snapshot == nil {
                        Text("Откройте приложение на iPhone и проверьте обновления.").foregroundStyle(.secondary)
                    }
                    if let snapshot = phone.snapshot, let race = snapshot.race {
                        Text(verbatim: snapshot.club).font(compact ? .footnote.bold() : .headline)
                        Text("Последние данные").font(.footnote).foregroundStyle(.yellow)
                        RaceReadout(race: race, compact: compact).opacity(0.7)
                    }
                }
            }
            .font(.footnote)
        } else if let snapshot = phone.snapshot {
            WatchPanel(snapshot: snapshot, phone: phone, compact: compact)
        } else {
            ProgressView().accessibilityLabel("Подключение к iPhone")
        }
    }

    @ViewBuilder private var controls: some View {
        if phone.disconnected {
            Button(action: phone.retry) {
                Label("Повторить", systemImage: "arrow.clockwise")
            }
            .buttonStyle(DashboardButtonStyle(primary: false))
        } else if let snapshot = phone.snapshot, let action = snapshot.action {
            Button {
                phone.submit(action, selection: snapshot.selection)
            } label: {
                if phone.refreshing {
                    Label("Обновляю…", systemImage: "arrow.triangle.2.circlepath")
                } else if phone.sending {
                    ProgressView().accessibilityLabel("Ожидание ответа")
                } else if action == .stop {
                    Label("Остановить", systemImage: "stop.fill")
                } else if snapshot.race?.driverName != nil {
                    Label("Для себя", systemImage: "play.fill")
                        .accessibilityLabel("Запустить инженера для себя")
                } else if snapshot.race?.phase == .finished {
                    Label("Ждать заезд", systemImage: "play.fill")
                        .accessibilityLabel("Запустить инженера для следующего заезда")
                } else {
                    Label("Запустить", systemImage: "play.fill")
                        .accessibilityLabel("Запустить голосового инженера")
                }
            }
            .buttonStyle(DashboardButtonStyle(primary: action == .start))
            .disabled(phone.sending || phone.refreshing)
            .id(action)
            .id(snapshot.selection)
        }
    }
}

private struct DashboardButtonStyle: ButtonStyle {
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(primary ? .black : .white)
            .tint(primary ? .black : .white)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(primary ? raceAccent : Color(white: 0.19), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private var commandWarning: some View {
    Text("Нет подтверждения").foregroundStyle(.yellow).font(.footnote)
}

private struct WatchPanel: View {
    let snapshot: WatchSnapshot
    let phone: PhoneConnection
    let compact: Bool

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: snapshot.club)
                .font(compact ? .footnote.bold() : .subheadline.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.65)
            Spacer(minLength: 2)
            VStack(spacing: snapshot.race == nil ? 5 : (compact ? 0 : 2)) {
                if phone.unconfirmed { commandWarning }
                if phone.retryTap && !phone.refreshing {
                    Text("Повторите нажатие").font(.footnote).foregroundStyle(.yellow)
                }
                if snapshot.audio == .off, snapshot.race?.phase != .finished, let readiness = snapshot.readiness {
                    ReadinessRow(readiness: readiness, compact: snapshot.race != nil)
                        .opacity(phone.refreshing ? 0.45 : 1)
                        .accessibilityHidden(phone.refreshing)
                }
                if !phone.refreshing { status }
                if let race = snapshot.race {
                    RaceReadout(race: race, compact: compact)
                        .opacity(snapshot.signalLost || phone.refreshing ? 0.65 : 1)
                }
            }
            Spacer(minLength: 2)
            if !phone.refreshing, let interval = snapshot.lapProgress(at: .now) {
                ProgressView(timerInterval: interval, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .progressViewStyle(.linear)
                .tint(raceAccent)
                .scaleEffect(x: 1, y: 0.3)
                .frame(height: 4)
                .padding(.horizontal, 2)
                .accessibilityLabel("Прогресс круга, оценка")
            }
        }
    }

    @ViewBuilder private func audioStatus(_ title: LocalizedStringKey, icon: String, color: Color) -> some View {
        if snapshot.race == nil && !snapshot.signalLost {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title2).accessibilityHidden(true)
                Text(title)
            }
            .foregroundStyle(color)
        } else {
            Label(title, systemImage: icon).foregroundStyle(color)
        }
    }

    @ViewBuilder private var status: some View {
        Group {
            if snapshot.waitingForNextHeat == true {
                Label("Случайный пилот", systemImage: "shuffle").foregroundStyle(.secondary)
            }
            if snapshot.preparingAudio == true {
                audioStatus("Подготовка звука", icon: "speaker.wave.1", color: .yellow)
            } else if snapshot.audio == .off, let race = snapshot.race, race.driverName != nil {
                if race.phase == .finished {
                    Label("Финиш", systemImage: "flag.checkered").foregroundStyle(.green)
                } else if !snapshot.signalLost {
                    Text("Запуск на iPhone").foregroundStyle(.secondary)
                }
            } else {
                switch snapshot.audio {
                case .off where snapshot.signalLost, .running where snapshot.signalLost: EmptyView()
                case .off:
                    switch snapshot.availability {
                    case .ready:
                        if let readiness = snapshot.readiness, snapshot.race?.phase != .finished {
                            readinessHint(readiness)
                        } else if snapshot.race == nil {
                            Image(systemName: "waveform").font(.title).foregroundStyle(raceAccent).padding(.vertical, 2)
                            Text("Голосовой инженер")
                        } else if snapshot.race?.phase == .finished {
                            Label("Финиш", systemImage: "flag.checkered").foregroundStyle(.green)
                        }
                    case .openPhone:
                        if snapshot.readiness?.profile == .unlock {
                            Text("Разблокируйте iPhone")
                        } else {
                            Text("Откройте приложение на iPhone")
                        }
                    case .busy: Text("Инженер занят другим пилотом или клубом")
                    case .disabled: Text("Включите инженера на iPhone")
                    case .signIn: Text("Войдите в клуб на iPhone")
                    case .unsupported: Text("Выберите клуб с авторизацией на iPhone")
                    }
                case .waiting:
                    if snapshot.waitingForNextHeat == true {
                        audioStatus("Жду следующий заезд", icon: "waveform", color: raceAccent)
                    } else if snapshot.race == nil || snapshot.signalLost {
                        audioStatus("Жду заезд", icon: "waveform", color: raceAccent)
                    } else {
                        Label("Заезд найден", systemImage: "flag").foregroundStyle(raceAccent)
                    }
                case .running: audioStatus("В эфире", icon: "waveform", color: .green)
                case .headphones: Text("Подключите наушники к iPhone")
                case .interrupted: Text("Проверьте звук на iPhone")
                }
            }
            if snapshot.signalLost {
                Label("Нет связи с табло", systemImage: "exclamationmark.triangle").foregroundStyle(.yellow)
            }
        }
        .font(.footnote)
    }

    @ViewBuilder private func readinessHint(_ readiness: WatchReadiness) -> some View {
        if readiness.output == .headphonesRequired {
            Text("Подключите наушники к iPhone").foregroundStyle(.yellow)
        } else if readiness.output == .unavailable {
            Text("Проверьте звук на iPhone").foregroundStyle(.yellow)
        } else if readiness.board == .offline || readiness.board == .stale {
            Text("Нет связи с табло").foregroundStyle(.yellow)
        } else if snapshot.race == nil {
            if readiness.board == .connecting {
                Text("Подключаюсь к табло")
            } else {
                Text("Инженер готов").foregroundStyle(.green)
            }
        }
    }
}

private struct ReadinessRow: View {
    let readiness: WatchReadiness
    let compact: Bool

    var body: some View {
        HStack(spacing: 7) {
            indicator("iphone", "iPhone на связи", .green)
            if readiness.profile == .ready {
                indicator("person.crop.circle.fill", "Вход выполнен", .green)
            } else {
                indicator("person.fill.xmark", "Проверьте вход на iPhone", .yellow)
            }
            switch readiness.output {
            case .headphones: indicator("headphones", "Наушники подключены", .green)
            case .bluetooth: indicator("headphones", "Звук через Bluetooth", .green)
            case .speaker: indicator("speaker.wave.2.fill", "Звук через динамик", .green)
            case .headphonesRequired: indicator("headphones", "Подключите наушники к iPhone", .yellow)
            case .unavailable: indicator("speaker.slash", "Проверьте звук на iPhone", .yellow)
            }
            switch readiness.board {
            case .online: indicator("flag.checkered", "Табло на связи", .green)
            case .connecting: indicator("flag.checkered", "Подключаюсь к табло", .secondary)
            case .offline, .stale: indicator("flag.checkered", "Нет связи с табло", .yellow)
            }
        }
    }

    private func indicator(_ symbol: String, _ label: LocalizedStringKey, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: compact ? 11 : 14, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: compact ? 19 : 28, height: compact ? 19 : 28)
            .background(color.opacity(0.16), in: Circle())
            .accessibilityLabel(Text(label))
    }
}

private struct RaceReadout: View {
    let race: WatchSnapshot.Race
    let compact: Bool
    @ScaledMetric(relativeTo: .caption2) private var caption = 11.0

    var body: some View {
        VStack(spacing: compact ? 0 : 2) {
            if let name = race.driverName {
                Text(verbatim: name)
                    .font(compact ? .caption.bold() : .footnote.bold())
                    .truncationMode(.tail)
            }
            HStack(spacing: 6) {
                if let position = race.position {
                    Text(verbatim: "P\(position)").foregroundStyle(raceAccent)
                        .accessibilityLabel("Позиция \(position)")
                }
                if let kart = race.kart {
                    Text(verbatim: "#\(kart)").accessibilityLabel("Карт \(kart)")
                }
                Group {
                    if race.phase == .paused {
                        Text("Пауза").foregroundStyle(.yellow)
                    } else if let laps = race.laps {
                        Text("Кругов: \(laps)")
                    } else if race.phase == .racing {
                        Text("Заезд идёт")
                    }
                }
                .font(.system(size: compact ? caption : caption + 1))
            }
            .font(compact ? .headline.bold() : .title3.bold())
            if race.best != nil || race.last != nil {
                HStack(spacing: 4) {
                    if let best = race.best { metric("Лучший", best) }
                    if race.best != nil && race.last != nil { Divider().padding(.vertical, 3) }
                    if let last = race.last { metric("Последний", last) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.footnote)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.65)
    }

    private func metric(_ title: LocalizedStringKey, _ time: String) -> some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: compact ? caption : caption + 1)).foregroundStyle(.secondary)
            Text(verbatim: time).font(.headline).fontDesign(.rounded)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
