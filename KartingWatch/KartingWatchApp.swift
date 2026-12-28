import SwiftUI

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

    var body: some View {
        ZStack {
            if phone.disconnected {
                ScrollView {
                    VStack(spacing: 5) {
                        if phone.needsUnlock {
                            Label("Разблокируйте iPhone", systemImage: "lock")
                        } else if phone.missingCompanion {
                            Label("Установите или обновите приложение на iPhone", systemImage: "iphone")
                        } else {
                            Label("Нет связи с iPhone", systemImage: "iphone.slash")
                            if phone.snapshot == nil {
                                Text("Откройте приложение на iPhone и проверьте обновления.").font(.caption2)
                            }
                            if let snapshot = phone.snapshot, let race = snapshot.race {
                                Text(verbatim: snapshot.club).font(.headline)
                                Text("Последние данные").font(.caption2).foregroundStyle(.yellow)
                                RaceReadout(race: race).opacity(0.7)
                            }
                        }
                        if phone.unconfirmed { commandWarning }
                        Button("Повторить", action: phone.retry).controlSize(.small)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 8)
                }
            } else if let snapshot = phone.snapshot {
                WatchPanel(snapshot: snapshot, phone: phone)
            } else {
                ProgressView().accessibilityLabel("Подключение к iPhone")
            }
        }
        .multilineTextAlignment(.center)
        .task(id: phase) {
            if phase == .active { await phone.follow() }
        }
        .task(id: phase == .active ? phone.controlsExpireAt : nil) {
            if phase == .active, let deadline = phone.controlsExpireAt { await phone.checkFreshness(at: deadline) }
        }
    }
}

private var commandWarning: some View {
    Text("Нет подтверждения").foregroundStyle(.yellow).font(.footnote)
}

private struct WatchPanel: View {
    let snapshot: WatchSnapshot
    let phone: PhoneConnection

    var body: some View {
        ScrollView {
            VStack(spacing: snapshot.race == nil ? 6 : 2) {
                Text(verbatim: snapshot.club)
                    .font(snapshot.race == nil ? .headline : .subheadline.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.65)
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
                    RaceReadout(race: race)
                        .opacity(snapshot.signalLost || phone.refreshing ? 0.65 : 1)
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
                        .accessibilityLabel("Прогресс круга, оценка")
                    }
                }
                if let action = snapshot.action { button(action) }
            }
            .padding(.horizontal, 8)
            .padding(.top, snapshot.race == nil ? 5 : 0)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func button(_ action: WatchCommand.Action) -> some View {
        Button {
            phone.submit(action, selection: snapshot.selection)
        } label: {
            if phone.refreshing {
                Label("Обновляю…", systemImage: "arrow.triangle.2.circlepath")
            } else if phone.sending {
                ProgressView().accessibilityLabel("Ожидание ответа")
            } else if action == .stop {
                Label("Остановить", systemImage: "stop.fill")
            } else if snapshot.race?.phase == .finished {
                Label("Ждать заезд", systemImage: "play.fill")
                    .accessibilityLabel("Запустить инженера для следующего заезда")
            } else {
                Label("Запустить", systemImage: "play.fill")
                    .accessibilityLabel("Запустить голосового инженера")
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(snapshot.race == nil ? .regular : .small)
        .tint(action == .start ? raceAccent : Color(white: 0.19))
        .foregroundStyle(action == .start ? .black : .white)
        .font(.headline).lineLimit(1).minimumScaleFactor(0.7)
        .disabled(phone.sending || phone.refreshing)
        .id(snapshot.selection)
    }

    @ViewBuilder private var status: some View {
        Group {
            if snapshot.preparingAudio == true {
                Label("Подготовка звука", systemImage: "speaker.wave.1").foregroundStyle(.yellow)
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
                    if snapshot.race == nil || snapshot.signalLost {
                        Label("Жду заезд", systemImage: "waveform").foregroundStyle(raceAccent)
                    } else {
                        Label("Заезд найден", systemImage: "flag").foregroundStyle(raceAccent)
                    }
                case .running: Label("В эфире", systemImage: "waveform").foregroundStyle(.green)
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

    var body: some View {
        VStack(spacing: 2) {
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
                .font(.caption2)
            }
            .font(.title3.bold())
            if let best = race.best { row("Лучший", best) }
            if let last = race.last { row("Последний", last) }
        }
        .font(.footnote)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.65)
    }

    private func row(_ title: LocalizedStringKey, _ time: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(verbatim: time).fontWeight(.semibold)
        }
        .accessibilityElement(children: .combine)
    }
}
