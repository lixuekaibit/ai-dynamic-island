import IslandCore
import SwiftUI

struct CollapsedIslandView: View {
    let store: IslandStore
    @State private var isHovered = false

    var body: some View {
        let hasWorking = store.hasWorkingAgent
        let companies = Array(store.collapsedRunningCompanies.prefix(hasWorking ? 3 : 4))
        let runningCount = store.visibleRunningAgents.count

        Group {
            if companies.isEmpty {
                idleContent
            } else {
                activeContent(companies: companies, runningCount: runningCount, hasWorking: hasWorking)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scaleEffect(isHovered ? 1.015 : 1.0)
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .animation(.spring(response: 0.34, dampingFraction: 0.80), value: hasWorking)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            store.toggleExpanded()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(isEmpty: companies.isEmpty, runningCount: runningCount, hasWorking: hasWorking))
        .accessibilityAddTraits(.isButton)
    }

    private func accessibilityText(isEmpty: Bool, runningCount: Int, hasWorking: Bool) -> String {
        if isEmpty {
            return "AI Dynamic Island 待机"
        }
        return hasWorking
            ? "AI Dynamic Island \(runningCount) 个活跃任务，正在处理中"
            : "AI Dynamic Island \(runningCount) 个活跃任务"
    }

    private var idleContent: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(IslandPalette.skyAccent.opacity(0.70))
                .frame(width: 5, height: 5)
            Text("待机")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(IslandPalette.textPrimary.opacity(0.84))
        }
        .padding(.horizontal, 14)
    }

    private func activeContent(companies: [AICompany], runningCount: Int, hasWorking: Bool) -> some View {
        ZStack {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    ForEach(Array(companies.enumerated()), id: \.element.key) { index, company in
                        CompanyLogoBadgeView(
                            size: 20,
                            company: company,
                            showActiveRing: index == 0 && company == .google
                        )
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Circle()
                        .fill(hasWorking ? IslandPalette.skyAccent : IslandPalette.emeraldDot)
                        .frame(width: 5.5, height: 5.5)
                        .shadow(color: (hasWorking ? IslandPalette.skyAccent : IslandPalette.emeraldDot).opacity(0.60), radius: 2.5)
                    Text("\(runningCount) 活跃")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(IslandPalette.textPrimary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(
                    Capsule()
                        .fill(IslandPalette.secondaryCobaltGradient)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(IslandPalette.cobaltPillBorder.opacity(0.58), lineWidth: 0.7)
                )
            }

            if hasWorking {
                WorkingWaveformView(isAnimating: true)
                    .transition(.opacity.combined(with: .scale(scale: 0.75)))
            }
        }
        .padding(.horizontal, 12)
    }
}
