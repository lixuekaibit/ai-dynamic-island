import SwiftUI

private enum WaveformMath {
    // Reference Image 2: 5-stop iridescent spectrum (Sky Cyan -> Vivid Blue -> Periwinkle -> Coral Pink -> Warm Amber)
    static let lightwaveGradient = LinearGradient(
        stops: [
            .init(color: IslandPalette.waveCyan, location: 0.00),
            .init(color: IslandPalette.waveBlue, location: 0.25),
            .init(color: IslandPalette.wavePurple, location: 0.50),
            .init(color: IslandPalette.wavePink, location: 0.76),
            .init(color: IslandPalette.waveAmber, location: 1.00)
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
        let primary = sin(time * 4.8 + phase)
        let secondary = sin(time * 7.6 - phase * 1.35)
        let tertiary = cos(time * 2.8 + phase * 0.70)
        let combined = primary * 0.54 + secondary * 0.28 + tertiary * 0.18
        let normalized = (combined + 1.0) * 0.5
        let sculpted = pow(max(0.0, min(1.0, normalized)), 1.08)
        let weighted = sculpted * amplitudeEnvelopes[index]
        return minHeight + range * CGFloat(weighted)
    }
}

/// Flowing 5-spectrum pill lightwave modeled after Reference Image 2.
struct WorkingWaveformView: View {
    var isAnimating: Bool = true

    // 9 rounded luminous pill bars with generous spacing and smooth edge-to-center wave envelope
    private static let barCount = 9
    private static let barWidth: CGFloat = 3.2
    private static let barSpacing: CGFloat = 3.2
    private static let minHeight: CGFloat = 4.0
    private static let maxHeight: CGFloat = 16.0
    private static let phaseOffsets: [Double] = [
        0.00, 0.72, 1.44, 2.16, 2.88, 3.60, 4.32, 5.04, 5.76
    ]
    private static let amplitudeEnvelopes: [Double] = [
        0.52, 0.76, 0.92, 0.84, 1.00, 0.84, 0.92, 0.76, 0.58
    ]
    private static let restingFractions: [Double] = [
        0.48, 0.84, 0.58, 0.36, 0.72, 0.42, 0.66, 0.88, 0.54
    ]

    private static var totalWidth: CGFloat {
        CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { context in
            let elapsed = isAnimating ? context.date.timeIntervalSinceReferenceDate : 0
            let bars = waveBars(elapsed: elapsed)

            ZStack {
                // Soft per-bar colored halo bloom matching each bar's spectrum color
                WaveformMath.lightwaveGradient
                    .mask { bars }
                    .blur(radius: 4.5)
                    .opacity(0.68)

                // Crisp luminous foreground capsules
                WaveformMath.lightwaveGradient
                    .mask { bars }
                    .overlay {
                        LinearGradient(
                            colors: [Color.white.opacity(0.32), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .mask { bars }
                    }
            }
            .frame(width: Self.totalWidth, height: Self.maxHeight)
        }
        .frame(width: Self.totalWidth, height: Self.maxHeight)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func waveBars(elapsed: TimeInterval) -> some View {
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
}

/// Compact 5-bar pill lightwave mirroring the exact 5-bar motif of Reference Image 2.
struct MiniWorkingPulseView: View {
    var isAnimating: Bool = true

    private static let barCount = 5
    private static let barWidth: CGFloat = 2.4
    private static let barSpacing: CGFloat = 2.2
    private static let minHeight: CGFloat = 3.5
    private static let maxHeight: CGFloat = 11.5
    private static let phaseOffsets: [Double] = [0.00, 1.15, 2.30, 3.45, 4.60]
    private static let amplitudeEnvelopes: [Double] = [0.82, 0.96, 0.62, 0.78, 0.92]
    private static let restingFractions: [Double] = [0.85, 0.70, 0.34, 0.56, 0.80]

    private static var totalWidth: CGFloat {
        CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barSpacing
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { context in
            let elapsed = isAnimating ? context.date.timeIntervalSinceReferenceDate : 0
            let bars = HStack(alignment: .center, spacing: Self.barSpacing) {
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

            ZStack {
                WaveformMath.lightwaveGradient
                    .mask { bars }
                    .blur(radius: 3.0)
                    .opacity(0.62)

                WaveformMath.lightwaveGradient
                    .mask { bars }
            }
            .frame(width: Self.totalWidth, height: Self.maxHeight)
        }
        .frame(width: Self.totalWidth, height: Self.maxHeight)
        .accessibilityHidden(true)
    }
}
