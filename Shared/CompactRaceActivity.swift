import SwiftUI

/// The small Live Activity is rendered by the iPhone extension for Smart Stack and CarPlay.
struct CompactRaceActivity: View {
    let club: String
    let state: RaceActivityAttributes.ContentState
    let stale: Bool
    var shortClub: String?
    var strings: Bundle = .main

    private var status: RaceActivityAttributes.ContentState.Status { state.status(stale: stale) }
    private let accent = Color(.accent)

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: symbol).foregroundStyle(accent).accessibilityHidden(true)
                if let name = state.driverName {
                    Text(verbatim: name).foregroundStyle(.secondary)
                } else if status == .finished {
                    Text("Finish", bundle: strings)
                } else {
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: club)
                        Text(verbatim: shortClub ?? club)
                    }
                    .accessibilityLabel(Text(verbatim: club))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let kart = state.kart {
                    Text(verbatim: "#" + kart).foregroundStyle(accent).bold()
                        .accessibilityLabel(Text("Kart", bundle: strings) + Text(verbatim: " " + kart))
                        .layoutPriority(1)
                }
            }
            .font(.caption.weight(.semibold))
            Group {
                switch status {
                case .waiting: Text("Waiting for race", bundle: strings)
                case .disconnected: Text("Disconnected", bundle: strings)
                case .stale: Text("Outdated", bundle: strings)
                case .live, .finished:
                    ViewThatFits(in: .horizontal) {
                        metrics(showIcon: true)
                        metrics(showIcon: false)
                    }
                }
            }
            .font(.system(.headline, design: .rounded, weight: .bold))
            .monospacedDigit()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        // The small ActivityKit family supplies the full platter, including its rounded edges.
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch status {
        case .live: "flag.fill"
        case .finished: "flag.checkered"
        case .waiting: "headphones"
        case .disconnected: "wifi.slash"
        case .stale: "clock"
        }
    }

    private func metrics(showIcon: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let position = state.position {
                Text(verbatim: "P\(position)").foregroundStyle(accent)
                    .accessibilityLabel(Text("Position", bundle: strings) + Text(verbatim: " \(position)"))
            }
            if let best = state.best {
                Spacer(minLength: 0)
                if showIcon { Image(systemName: "stopwatch").font(.caption).accessibilityHidden(true) }
                Text(verbatim: best)
                    .accessibilityLabel(Text("Best lap", bundle: strings) + Text(verbatim: " " + best))
            } else if status == .live, let count = state.remaining ?? state.laps {
                Spacer(minLength: 0)
                Text(state.remaining == nil ? "Laps" : "Remaining", bundle: strings).font(.caption)
                    .accessibilityLabel(Text(state.remaining == nil ? "Laps" : "Laps left", bundle: strings))
                Text(verbatim: String(count)).layoutPriority(1)
            } else if state.position == nil, status == .live {
                Text("On track", bundle: strings)
            } else if state.position == nil {
                Text(verbatim: state.driverName == nil ? club : String(localized: "Finish", bundle: strings))
            }
        }
    }
}
