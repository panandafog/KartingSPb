import KartingCore
import SwiftUI

struct LiveLapScales {
    let last: LapTimeScale
    let best: LapTimeScale
    let average: LapTimeScale

    init(_ drivers: [LiveDriver]) {
        last = LapTimeScale(drivers.compactMap(\.lastLap))
        best = LapTimeScale(drivers.compactMap(\.bestLap))
        average = LapTimeScale(drivers.compactMap(\.averageLap))
    }
}

struct LiveDriverRow: View {
    let scales: LiveLapScales
    let driver: LiveDriver
    let pilot: PilotPresentation
    let showsLapProgress: Bool
    let lapInterval: ClosedRange<Date>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(driver.position.map { String($0) } ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                ActivityBoxPortrait(pilot: pilot.identity.activityBox, size: 28)
                Text(pilot.name)
                    .fontWeight(.medium)
                if pilot.isMe { Text("Вы").font(.caption).foregroundStyle(.tint) }
                Spacer()
                if let kart = driver.kart {
                    Text("Карт №\(kart)")
                        .foregroundStyle(.secondary)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { stats }
                VStack(alignment: .leading, spacing: 4) { stats }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            let previous = [driver.previousLap, driver.lapBeforePrevious].compactMap { $0 }
            if !previous.isEmpty {
                Text(String(localized: "До этого: \(previous.map(liveLapTime).joined(separator: " · "))"))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if driver.currentLapTime != nil || driver.sessionTime != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { timers }
                    VStack(alignment: .leading, spacing: 4) { timers }
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            let pits = [driver.pitCount.map { String(localized: "Пит-стопов: \($0)") },
                        driver.pitTime.map { String(localized: "Время пит-стопа: \(ArchiveTime.formatted($0))") }].compactMap { $0 }
            if !pits.isEmpty {
                Text(pits.joined(separator: " · "))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let gap = driver.leaderGap {
                Text("\(gap.formatted) до лидера")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let interval = driver.interval {
                Text("\(interval.formatted) до предыдущего")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let stint = driver.stint, let number = stint.number, number > 0 {
                let info = [
                    String(localized: "Стинт \(number)"),
                    stint.laps.map { String(localized: "Кругов: \($0)") },
                    stint.averageLap.map { String(localized: "Средний: \(liveLapTime($0))") },
                    stint.bestLap.map { String(localized: "Лучший: \(liveLapTime($0))") }
                ].compactMap { $0 }
                Text(info.joined(separator: " · "))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if showsLapProgress {
                LiveLapProgressBar(interval: lapInterval)
            }
        }
    }

    @ViewBuilder private var stats: some View {
        if let model = driver.kartModel { Text(model) }
        if let laps = driver.laps { Text("Кругов: \(laps)") }
        if let last = driver.lastLap { Text("Последний: \(liveLapTime(last))").lapTint(last, in: scales.last) }
        if let best = driver.bestLap { Text("Лучший: \(liveLapTime(best))").lapTint(best, in: scales.best) }
        if let average = driver.averageLap { Text("Средний: \(liveLapTime(average))").lapTint(average, in: scales.average) }
    }

    @ViewBuilder private var timers: some View {
        if let current = driver.currentLapTime { Text("На круге: \(ArchiveTime.formatted(current))") }
        if let session = driver.sessionTime { Text("В сессии: \(ArchiveTime.formatted(session))") }
    }
}

struct LiveLapProgressBar: View {
    let interval: ClosedRange<Date>?
    @Environment(\.scenePhase) private var phase
    @State private var completed: ClosedRange<Date>?

    var body: some View {
        if let interval, interval.lowerBound < interval.upperBound {
            #if DEBUG && targetEnvironment(simulator)
            if StoreScene.selected == .live {
                bar(Self.fraction(in: interval, at: StoreScene.replayTime))
            } else {
                movingBar(interval)
            }
            #else
            movingBar(interval)
            #endif
        } else {
            ProgressView(value: 0).accessibilityHidden(true)
        }
    }

    // Only the fill follows the display clock. A new lap or a resumed scene
    // picks up its actual position without animating backwards from the last lap.
    private func movingBar(_ interval: ClosedRange<Date>) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: phase != .active || completed == interval)) { frame in
            let fraction = Self.fraction(in: interval, at: frame.date)
            bar(fraction)
                .onChange(of: fraction >= 1 ? interval : nil, initial: true) { _, finished in
                    completed = finished
                }
        }
    }

    static func fraction(in interval: ClosedRange<Date>, at date: Date) -> Double {
        let duration = interval.upperBound.timeIntervalSince(interval.lowerBound)
        guard duration > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(interval.lowerBound) / duration))
    }

    private func bar(_ fraction: Double) -> some View {
        GeometryReader { area in
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule().fill(.tint).frame(width: area.size.width * fraction)
                }
        }
        .frame(height: 4)
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Оценка прогресса круга"))
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}
