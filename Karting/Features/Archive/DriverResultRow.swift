import KartingCore
import SwiftUI

struct DriverResultRow: View {
    @State private var showsPrimoPortrait = false
    let result: DriverResult
    let pilot: PilotPresentation
    let scale: LapTimeScale

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(result.position ?? "—")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 22, alignment: .leading)
                .accessibilityLabel(String(localized: "Место \(result.position ?? String(localized: "не указано"))"))
            Group {
                if result.publishedName == nil {
                    Image(systemName: "steeringwheel")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                } else if pilot.track == .primo {
                    PrimoMemberPortrait(name: pilot.name, finish: PilotRaceMatch.Finish(result), size: 28)
                } else {
                    ActivityBoxPortrait(pilot: pilot.identity.activityBox, size: 28)
                }
            }
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(result.resultLabel)
                    if pilot.isMe { Text("Вы").font(.caption).foregroundStyle(.tint) }
                }
                if showsPrimoPortrait { DataSourceNotice(.apexPhoto) }
                if let nickname = result.nickname {
                    Text(nickname)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let crew = result.crew {
                    Text(crew)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    if let kart = result.secondaryKart { Text("Карт №\(kart)") }
                    if let laps = result.laps { Text("Кругов: \(laps)") }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                if let best = result.bestLap {
                    Text(best)
                        .lapTint(ArchiveTime.milliseconds(best), in: scale)
                        .accessibilityLabel(String(localized: "Лучший круг \(best)"))
                        .accessibilityIdentifier("best-lap-\(result.id)")
                }
                if let gap = result.leaderGap {
                    Text(gap).font(.caption).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
        }
        .onPreferenceChange(PrimoPortraitVisible.self) { showsPrimoPortrait = $0 }
    }
}
