import KartingCore
import SwiftUI

/// Relative pace within one set of comparable times, in milliseconds.
struct LapTimeScale: Sendable {
    private let fastest: Int
    private let slowest: Int

    init(_ times: some Sequence<Int>) {
        var low = Int.max
        var high = 0
        for time in times where time > 0 {
            low = min(low, time)
            high = max(high, time)
        }
        fastest = low
        slowest = high
    }

    static let empty = LapTimeScale([])

    // Long time-sorted leaderboards already convey pace by rank.
    static func leaderboard<Row>(_ rows: [Row], time: (Row) -> Int?) -> Self {
        rows.count <= 50 ? Self(rows.compactMap(time)) : .empty
    }

    func fraction(_ time: Int?) -> Double? {
        guard fastest < slowest, let time, (fastest...slowest).contains(time) else { return nil }
        return Double(time - fastest) / Double(slowest - fastest)
    }

    // Darker inks on light backgrounds keep the middle of the scale legible.
    static func color(at fraction: Double, scheme: ColorScheme) -> Color {
        let green = scheme == .dark ? SIMD3<Double>(68, 224, 135) : SIMD3<Double>(0, 112, 59)
        let amber = scheme == .dark ? SIMD3<Double>(255, 202, 71) : SIMD3<Double>(152, 100, 0)
        let red = scheme == .dark ? SIMD3<Double>(255, 112, 108) : SIMD3<Double>(192, 38, 42)
        let rgb = fraction < 0.5 ? green + (amber - green) * (2 * fraction)
                                 : amber + (red - amber) * (2 * fraction - 1)
        return Color(red: rgb.x / 255, green: rgb.y / 255, blue: rgb.z / 255)
    }
}

struct LapTimeTable {
    let laps: LapTimeScale
    let sectors: [LapTimeScale]

    init(_ rows: [LapResult]) {
        let valid = rows.filter(\.isPaceLap)
        laps = LapTimeScale(valid.compactMap(\.time))
        sectors = (0..<(valid.map { $0.sectors.count }.max() ?? 0)).map { index in
            LapTimeScale(valid.compactMap { $0.sectors.indices.contains(index) ? $0.sectors[index] : nil })
        }
    }
}

private struct LapTimeTint: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    let fraction: Double?

    func body(content: Content) -> some View {
        if let fraction {
            content.foregroundStyle(LapTimeScale.color(at: fraction, scheme: scheme))
                .bold(fraction == 0)
                .underline(differentiate && fraction == 1)
        } else {
            content
        }
    }
}

extension View {
    func lapTint(_ time: Int?, in scale: LapTimeScale) -> some View {
        modifier(LapTimeTint(fraction: scale.fraction(time)))
    }
}
