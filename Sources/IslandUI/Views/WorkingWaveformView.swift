import SwiftUI

private enum WaveformMath {
    static let luminousGradient = LinearGradient(
        colors: [
            IslandPalette.geminiBlue,
            IslandPalette.geminiViolet,
            IslandPalette.geminiCyan,
            IslandPalette.emerald
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    static func barHeight(
        at index: Int,
        time: TimeInterval,
        isAnimating: Bool,
        minHeight: CGFloat,
        maxHeight: CGFloat,
        phaseOffsets: [Double],
        amplitudeEnvelopes: [Double],
        restingFractions: [Double]
    ) -> CGFloat {
        let range = maxHeight - minHeight
        guard isAnimating else {
            return minHeight + range * CGFloat(restingFractions[index])
        }

        let phase = phaseOffsets[index]
        let primary = sin(time * 5.2 + phase)
        let secondary = sin(time * 8.3 - phase * 1.45)
        let tertiary = cos(time * 3.1 + phase * 0.75)
        let combined = primary * 0.52 + secondary * 0.30 + tertiary * 0.18
        let normalized = (combined + 1.0) * 0.5
        let sculpted = pow(max(0.0, min(1.0, normalized)), 1.15)
        let weighted = sculpted * amplitudeEnvelopes[index]
        return minHeight + range * CGFloat(weighted)
    }
}

struct WorkingWaveformView: View {
    var isAnimating: Bool = true

    // 12-bar wide flowing wave (~57.5pt, ~2.5x the original 22.1pt 5-bar width).
    private static let barCount = 12
    private static let barWidth: CGFloat = 2.5
    private static let barSpacing: CGFloat = 2.5
    private static let minHeight: CGFloat = 3.5
    private static let maxHeight: CGFloat = 15.0
    private static let phaseOffsets: [Double] = [
        0.00, 0.55, 1.10, 1.65, 2.20, 2.75,
        3.30, 3.85, 4.40, 4.95, 5.50, 6.05
    ]
    private static let amplitudeEnvelopes: [Double] = [
        0.38, 0.56, 0.74, 0.88, 0.96, 1.00,
        1.00, 0.96, 0.88, 0.74, 0.56, 0.38
    ]
    private static let restingFractions: [Double] = [
        0.20, 0.34, 0.52, 0.68, 0.82, 0.92,
        0.86, 0.72, 0.56, 0.40, 0.28, 0.18
    ]

    private static var totalWidth: CGFloat {
        CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { context in
            let elapsed = isAnimating ? context.date.timeIntervalSinceReferenceDate : 0
            WaveformMath.luminousGradient
                .mask {
                    HStack(alignment: .center, spacing: Self.barSpacing) {
                        ForEach(0..<Self.barCount, id: \.self) { index in
                            Capsule(style: .continuous)
                                .frame(
                                    width: Self.barWidth,
                                    height: WaveformMath.barHeight(
                                        at: index,
                                        time: elapsed,
                                        isAnimating: isAnimating,
                                        minHeight: Self.minHeight,
                                        maxHeight: Self.maxHeight,
                                        phaseOffsets: Self.phaseOffsets,
                                        amplitudeEnvelopes: Self.amplitudeEnvelopes,
                                        restingFractions: Self.restingFractions
                                    )
                                )
                        }
                    }
                    .frame(width: Self.totalWidth, height: Self.maxHeight)
                }
                .frame(width: Self.totalWidth, height: Self.maxHeight)
                .shadow(color: IslandPalette.geminiCyan.opacity(0.35), radius: 3)
        }
        .frame(width: Self.totalWidth, height: Self.maxHeight)
        .accessibilityHidden(true)
    }
}

struct MiniWorkingPulseView: View {
    var isAnimating: Bool = true

    private static let barCount = 3
    private static let barWidth: CGFloat = 2.0
    private static let barSpacing: CGFloat = 1.6
    private static let minHeight: CGFloat = 3.0
    private static let maxHeight: CGFloat = 9.0
    private static let phaseOffsets: [Double] = [0.20, 1.85, 3.55]
    private static let amplitudeEnvelopes: [Double] = [0.78, 1.00, 0.78]
    private static let restingFractions: [Double] = [0.42, 0.85, 0.36]

    private static var totalWidth: CGFloat {
        CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { context in
            let elapsed = isAnimating ? context.date.timeIntervalSinceReferenceDate : 0
            WaveformMath.luminousGradient
                .mask {
                    HStack(alignment: .center, spacing: Self.barSpacing) {
                        ForEach(0..<Self.barCount, id: \.self) { index in
                            Capsule(style: .continuous)
                                .frame(
                                    width: Self.barWidth,
                                    height: WaveformMath.barHeight(
                                        at: index,
                                        time: elapsed,
                                        isAnimating: isAnimating,
                                        minHeight: Self.minHeight,
                                        maxHeight: Self.maxHeight,
                                        phaseOffsets: Self.phaseOffsets,
                                        amplitudeEnvelopes: Self.amplitudeEnvelopes,
                                        restingFractions: Self.restingFractions
                                    )
                                )
                        }
                    }
                    .frame(width: Self.totalWidth, height: Self.maxHeight)
                }
                .frame(width: Self.totalWidth, height: Self.maxHeight)
                .shadow(color: IslandPalette.geminiCyan.opacity(0.30), radius: 2)
        }
        .frame(width: Self.totalWidth, height: Self.maxHeight)
        .accessibilityHidden(true)
    }
}
