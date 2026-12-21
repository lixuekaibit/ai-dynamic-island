import IslandCore
import SwiftUI

struct CollapsedIslandView: View {
    let store: IslandStore
    @State private var isHovered = false

    var body: some View {
        let hasWorking = store.hasWorkingAgent
        let companies = Array(store.collapsedRunningCompanies.prefix(hasWorking ? 3 : 4))
        let runningCount = store.visibleRunningAgents.count
        let pendingCount = store.pendingApprovalCount
        let retainedCount = store.retainedApprovalCount

        Group {
            if companies.isEmpty {
                if pendingCount > 0 {
                    centeredPendingApprovalPill(count: pendingCount)
                } else if retainedCount > 0 {
                    centeredRetainedApprovalPill(count: retainedCount)
                } else {
                    idleContent
                }
            } else {
                activeContent(
                    companies: companies,
                    runningCount: runningCount,
                    hasWorking: hasWorking,
                    pendingCount: pendingCount,
                    retainedCount: retainedCount
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scaleEffect(isHovered ? 1.015 : 1.0)
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .animation(.spring(response: 0.34, dampingFraction: 0.80), value: hasWorking)
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: pendingCount)
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: retainedCount)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            if companies.isEmpty {
                if pendingCount > 0 {
                    _ = store.resumePendingApprovals()
                } else if retainedCount > 0 {
                    store.openApprovalQueueOverview()
                } else {
                    store.toggleExpanded()
                }
            } else {
                store.toggleExpanded()
            }
        }
        .accessibilityElement(children: companies.isEmpty || (pendingCount == 0 && retainedCount == 0) ? .combine : .contain)
        .accessibilityLabel(
            accessibilityText(
                isEmpty: companies.isEmpty,
                runningCount: runningCount,
                hasWorking: hasWorking,
                pendingCount: pendingCount,
                retainedCount: retainedCount
            )
        )
        .accessibilityAddTraits(.isButton)
    }

    private func accessibilityText(
        isEmpty: Bool,
        runningCount: Int,
        hasWorking: Bool,
        pendingCount: Int,
        retainedCount: Int
    ) -> String {
        if pendingCount > 0 {
            if isEmpty {
                return "AI Dynamic Island \(pendingCount) 项待审批，点击处理"
            }
            return "AI Dynamic Island \(runningCount) 个活跃任务，\(pendingCount) 项待审批"
        }
        if retainedCount > 0 {
            if isEmpty {
                return "AI Dynamic Island \(retainedCount) 项待续处理，点击查看"
            }
            return "AI Dynamic Island \(runningCount) 个活跃任务，\(retainedCount) 项待续处理"
        }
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

    private func centeredPendingApprovalPill(count: Int) -> some View {
        pendingApprovalPill(count: count)
            .padding(.horizontal, 12)
    }

    private func centeredRetainedApprovalPill(count: Int) -> some View {
        retainedApprovalPill(count: count)
            .padding(.horizontal, 12)
    }

    private func pendingApprovalPill(count: Int) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(IslandPalette.amber)
                .frame(width: 5.5, height: 5.5)
                .shadow(color: IslandPalette.amber.opacity(0.78), radius: 2.8)
            Text("\(count) 待审批")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(IslandPalette.amber)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [
                            IslandPalette.amber.opacity(0.22),
                            IslandPalette.amberDeep.opacity(0.14)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .overlay(
            Capsule()
                .strokeBorder(IslandPalette.amberBorder, lineWidth: 0.75)
        )
        .fixedSize()
    }

    private func retainedApprovalPill(count: Int) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(IslandPalette.amber.opacity(0.92))
                .frame(width: 5.5, height: 5.5)
                .shadow(color: IslandPalette.amber.opacity(0.45), radius: 2.2)
            Text("\(count) 待续处理")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(IslandPalette.skyAccent)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [
                            IslandPalette.amber.opacity(0.16),
                            IslandPalette.badgeFillTop.opacity(0.92)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            IslandPalette.amber.opacity(0.55),
                            IslandPalette.skyAccent.opacity(0.48)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 0.75
                )
        )
        .fixedSize()
    }

    private func activeContent(
        companies: [AICompany],
        runningCount: Int,
        hasWorking: Bool,
        pendingCount: Int,
        retainedCount: Int
    ) -> some View {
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

                if pendingCount > 0 {
                    Button {
                        _ = store.resumePendingApprovals()
                    } label: {
                        pendingApprovalPill(count: pendingCount)
                    }
                    .buttonStyle(.plain)
                    .help("点击继续处理待审批任务")
                    .accessibilityLabel("\(pendingCount) 项待审批，点击继续处理")
                } else if retainedCount > 0 {
                    Button {
                        store.openApprovalQueueOverview()
                    } label: {
                        retainedApprovalPill(count: retainedCount)
                    }
                    .buttonStyle(.plain)
                    .help("点击查看离开保留任务")
                    .accessibilityLabel("\(retainedCount) 项待续处理，点击查看未处理列表")
                } else {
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
            }

            if hasWorking {
                WorkingWaveformView(isAnimating: true)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.75)))
            }
        }
        .padding(.horizontal, 12)
    }
}
