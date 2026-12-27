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
                WatchPanel(snapshot: snapshot, sending: phone.sending, unconfirmed: phone.unconfirmed, toggle: phone.toggle)
            } else {
                ProgressView().accessibilityLabel("Подключение к iPhone")
            }
        }
        .multilineTextAlignment(.center)
        .task(id: phase) {
            if phase == .active { await phone.follow() }
        }
    }
}

private var commandWarning: some View {
    Text("Нет подтверждения").foregroundStyle(.yellow).font(.footnote)
}

private struct WatchPanel: View {
    let snapshot: WatchSnapshot
    let sending: Bool
    let unconfirmed: Bool
    let toggle: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: snapshot.race == nil ? 6 : 2) {
                Text(verbatim: snapshot.club)
                    .font(snapshot.race == nil ? .headline : .subheadline.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.65)
                if unconfirmed { commandWarning }
                status
                if let race = snapshot.race {
                    RaceReadout(race: race)
                        .opacity(snapshot.signalLost ? 0.65 : 1)
                    if let interval = snapshot.lapProgress(at: .now) {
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
        Button(action: toggle) {
            if sending {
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
        .disabled(sending)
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
                        if snapshot.race == nil {
                            Image(systemName: "waveform").font(.title).foregroundStyle(raceAccent).padding(.vertical, 2)
                            Text("Голосовой инженер")
                        } else if snapshot.race?.phase == .finished {
                            Label("Финиш", systemImage: "flag.checkered").foregroundStyle(.green)
                        }
                    case .openPhone: Text("Откройте приложение на iPhone")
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
