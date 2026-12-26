import IslandCore
import SwiftUI

struct CollapsedIslandView: View {
    let store: IslandStore
    var screenMetrics: ScreenMetrics = IslandDisplayContext.defaultFallback
    @State private var isHovered = false

    var body: some View {
        let hasWorking = store.hasWorkingAgent
        let reminder = store.centerReminderNotice
        let reminderCount = store.unhandledNoticeCount
        let hasReminder = reminder != nil
        let companies = Array(store.collapsedRunningCompanies.prefix(hasReminder ? 2 : (hasWorking ? 3 : 4)))
        let runningCount = store.visibleRunningAgents.count
        let pendingCount = store.pendingApprovalCount
        let retainedCount = store.retainedApprovalCount
        let hasPhysicalNotch = screenMetrics.hasPhysicalNotch
        let topBarHeight = max(34, screenMetrics.safeAreaTop)

        Group {
            if hasPhysicalNotch, let reminder {
                notchWithReminderContent(
                    companies: companies,
                    runningCount: runningCount,
                    hasWorking: hasWorking,
                    pendingCount: pendingCount,
                    retainedCount: retainedCount,
                    reminder: reminder,
                    reminderCount: reminderCount,
                    topBarHeight: topBarHeight
                )
            } else if companies.isEmpty {
                idleOrApprovalContent(
                    pendingCount: pendingCount,
                    retainedCount: retainedCount,
                    reminder: reminder,
                    reminderCount: reminderCount
                )
            } else {
                activeContent(
                    companies: companies,
                    runningCount: runningCount,
                    hasWorking: hasWorking,
                    pendingCount: pendingCount,
                    retainedCount: retainedCount,
                    reminder: hasPhysicalNotch ? nil : reminder,
                    reminderCount: reminderCount
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scaleEffect(isHovered ? 1.015 : 1.0)
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .animation(.spring(response: 0.34, dampingFraction: 0.80), value: hasWorking)
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: pendingCount)
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: retainedCount)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: reminderCount)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: reminder?.id)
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
                } else if let reminder {
                    store.openUnhandledNotice(id: reminderCount == 1 ? reminder.id : nil)
                } else {
                    store.toggleExpanded()
                }
            } else {
                store.toggleExpanded()
            }
        }
        .accessibilityElement(
            children: (companies.isEmpty && pendingCount == 0 && retainedCount == 0 && !hasReminder)
                ? .combine
                : .contain
        )
        .accessibilityLabel(
            accessibilityText(
                isEmpty: companies.isEmpty,
                runningCount: runningCount,
                hasWorking: hasWorking,
                pendingCount: pendingCount,
                retainedCount: retainedCount,
                reminder: reminder,
                reminderCount: reminderCount
            )
        )
        .accessibilityAddTraits(.isButton)
    }

    private func accessibilityText(
        isEmpty: Bool,
        runningCount: Int,
        hasWorking: Bool,
        pendingCount: Int,
        retainedCount: Int,
        reminder: ExtensionNotice?,
        reminderCount: Int
    ) -> String {
        let reminderSuffix = reminder.map { "，\(reminderCount) 条未处理提醒：\($0.title)" } ?? ""
        if pendingCount > 0 {
            if isEmpty {
                return "AI Dynamic Island \(pendingCount) 项待审批\(reminderSuffix)，点击处理"
            }
            return "AI Dynamic Island \(runningCount) 个活跃任务，\(pendingCount) 项待审批\(reminderSuffix)"
        }
        if retainedCount > 0 {
            if isEmpty {
                return "AI Dynamic Island \(retainedCount) 项待续处理\(reminderSuffix)，点击查看"
            }
            return "AI Dynamic Island \(runningCount) 个活跃任务，\(retainedCount) 项待续处理\(reminderSuffix)"
        }
        if isEmpty {
            if let reminder {
                return "AI Dynamic Island \(reminderCount) 条未处理提醒：\(reminder.title)，点击查看"
            }
            return "AI Dynamic Island 待机"
        }
        return hasWorking
            ? "AI Dynamic Island \(runningCount) 个活跃任务，正在处理中\(reminderSuffix)"
            : "AI Dynamic Island \(runningCount) 个活跃任务\(reminderSuffix)"
    }

    @ViewBuilder
    private func idleOrApprovalContent(
        pendingCount: Int,
        retainedCount: Int,
        reminder: ExtensionNotice?,
        reminderCount: Int
    ) -> some View {
        if let reminder, pendingCount > 0 {
            HStack(spacing: 6) {
                Spacer(minLength: 4)

                centerReminderPill(
                    notice: reminder,
                    count: reminderCount,
                    maxWidth: 224
                )
                .layoutPriority(1)

                Spacer(minLength: 4)

                Button {
                    _ = store.resumePendingApprovals()
                } label: {
                    pendingApprovalPill(count: pendingCount)
                }
                .buttonStyle(.plain)
                .help("点击继续处理待审批任务")
                .accessibilityLabel("\(pendingCount) 项待审批，点击继续处理")
            }
            .padding(.horizontal, 12)
        } else if let reminder, retainedCount > 0 {
            HStack(spacing: 6) {
                Spacer(minLength: 4)

                centerReminderPill(
                    notice: reminder,
                    count: reminderCount,
                    maxWidth: 212
                )
                .layoutPriority(1)

                Spacer(minLength: 4)

                Button {
                    store.openApprovalQueueOverview()
                } label: {
                    retainedApprovalPill(count: retainedCount)
                }
                .buttonStyle(.plain)
                .help("点击查看离开保留任务")
                .accessibilityLabel("\(retainedCount) 项待续处理，点击查看未处理列表")
            }
            .padding(.horizontal, 12)
        } else if let reminder {
            centerReminderPill(
                notice: reminder,
                count: reminderCount,
                maxWidth: 244
            )
            .padding(.horizontal, 12)
        } else if pendingCount > 0 {
            centeredPendingApprovalPill(count: pendingCount)
        } else if retainedCount > 0 {
            centeredRetainedApprovalPill(count: retainedCount)
        } else {
            idleContent
        }
    }

    private func notchWithReminderContent(
        companies: [AICompany],
        runningCount: Int,
        hasWorking: Bool,
        pendingCount: Int,
        retainedCount: Int,
        reminder: ExtensionNotice,
        reminderCount: Int,
        topBarHeight: CGFloat
    ) -> some View {
        VStack(spacing: 0) {
            Group {
                if companies.isEmpty {
                    if pendingCount > 0 {
                        HStack {
                            Spacer(minLength: 0)
                            Button {
                                _ = store.resumePendingApprovals()
                            } label: {
                                pendingApprovalPill(count: pendingCount)
                            }
                            .buttonStyle(.plain)
                            .help("点击继续处理待审批任务")
                            .accessibilityLabel("\(pendingCount) 项待审批，点击继续处理")
                        }
                        .padding(.horizontal, 12)
                    } else if retainedCount > 0 {
                        HStack {
                            Spacer(minLength: 0)
                            Button {
                                store.openApprovalQueueOverview()
                            } label: {
                                retainedApprovalPill(count: retainedCount)
                            }
                            .buttonStyle(.plain)
                            .help("点击查看离开保留任务")
                            .accessibilityLabel("\(retainedCount) 项待续处理，点击查看未处理列表")
                        }
                        .padding(.horizontal, 12)
                    } else {
                        Color.clear
                    }
                } else {
                    HStack(spacing: 8) {
                        companyLogosRow(companies: companies)

                        Spacer(minLength: 8)

                        rightStatusBadge(
                            runningCount: runningCount,
                            hasWorking: hasWorking,
                            pendingCount: pendingCount,
                            retainedCount: retainedCount
                        )
                    }
                    .padding(.horizontal, 12)
                }
            }
            .frame(height: topBarHeight)

            ZStack(alignment: .top) {
                Rectangle()
                    .fill(IslandPalette.separatorGradient.opacity(0.45))
                    .frame(height: 0.7)

                centerReminderPill(
                    notice: reminder,
                    count: reminderCount,
                    maxWidth: 260
                )
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
            .frame(height: IslandGeometryCalculator.notchReminderChinHeight)
        }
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

    private func centerReminderPill(
        notice: ExtensionNotice,
        count: Int,
        maxWidth: CGFloat
    ) -> some View {
        let appearance = reminderPillAppearance(for: notice)

        return Button {
            store.openUnhandledNotice(id: count == 1 ? notice.id : nil)
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: appearance.symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(appearance.accent)
                    .fixedSize()

                Text(notice.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(IslandPalette.textPrimary.opacity(0.96))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if count > 1 {
                    Text("+\(count - 1)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(appearance.accent)
                        .monospacedDigit()
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(appearance.chipFill))
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(appearance.background))
            .overlay(Capsule().strokeBorder(appearance.border, lineWidth: 0.75))
            .frame(maxWidth: maxWidth)
        }
        .buttonStyle(.plain)
        .help(count > 1 ? "点击查看 \(count) 条未处理提醒" : "点击查看提醒详情")
        .accessibilityLabel(
            count > 1
                ? "提醒：\(notice.title)，共 \(count) 条未处理"
                : "提醒：\(notice.title)，点击查看详情"
        )
    }

    private func reminderPillAppearance(
        for notice: ExtensionNotice
    ) -> (symbol: String, accent: Color, background: LinearGradient, border: Color, chipFill: Color) {
        if notice.style == .error {
            return (
                symbol: "exclamationmark.circle.fill",
                accent: IslandPalette.coralRed,
                background: LinearGradient(
                    colors: [
                        Color(red: 0.420, green: 0.120, blue: 0.175).opacity(0.62),
                        Color(red: 0.280, green: 0.080, blue: 0.120).opacity(0.56)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                border: IslandPalette.softRed.opacity(0.55),
                chipFill: IslandPalette.softRed.opacity(0.24)
            )
        }
        if notice.style == .warning || notice.priority == .urgent {
            return (
                symbol: "bell.badge.fill",
                accent: IslandPalette.amber,
                background: LinearGradient(
                    colors: [
                        IslandPalette.amber.opacity(0.20),
                        IslandPalette.amberDeep.opacity(0.12)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                border: IslandPalette.amberBorder.opacity(0.85),
                chipFill: IslandPalette.amber.opacity(0.22)
            )
        }
        if notice.style == .completion {
            return (
                symbol: "checkmark.circle.fill",
                accent: IslandPalette.skyAccent,
                background: LinearGradient(
                    colors: [
                        IslandPalette.badgeFillTop.opacity(0.95),
                        IslandPalette.badgeFillBottom.opacity(0.92)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                border: IslandPalette.skyAccent.opacity(0.58),
                chipFill: IslandPalette.skyAccent.opacity(0.20)
            )
        }
        return (
            symbol: "bell.fill",
            accent: IslandPalette.skyAccent,
            background: LinearGradient(
                colors: [
                    IslandPalette.badgeFillTop.opacity(0.95),
                    IslandPalette.badgeFillBottom.opacity(0.92)
                ],
                startPoint: .top,
                endPoint: .bottom
            ),
            border: IslandPalette.badgeBorder.opacity(0.82),
            chipFill: IslandPalette.skyAccent.opacity(0.18)
        )
    }

    private func companyLogosRow(companies: [AICompany]) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(companies.enumerated()), id: \.element.key) { index, company in
                CompanyLogoBadgeView(
                    size: 20,
                    company: company,
                    showActiveRing: index == 0 && company == .google
                )
            }
        }
    }

    @ViewBuilder
    private func rightStatusBadge(
        runningCount: Int,
        hasWorking: Bool,
        pendingCount: Int,
        retainedCount: Int
    ) -> some View {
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
            .fixedSize()
        }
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

    @ViewBuilder
    private func activeContent(
        companies: [AICompany],
        runningCount: Int,
        hasWorking: Bool,
        pendingCount: Int,
        retainedCount: Int,
        reminder: ExtensionNotice?,
        reminderCount: Int
    ) -> some View {
        if let reminder {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    companyLogosRow(companies: companies)

                    if hasWorking {
                        MiniWorkingPulseView(isAnimating: true)
                            .scaleEffect(0.75)
                            .frame(width: 17, height: 11)
                            .allowsHitTesting(false)
                            .transition(.opacity.combined(with: .scale(scale: 0.75)))
                    }
                }
                .fixedSize()

                Spacer(minLength: 4)

                centerReminderPill(
                    notice: reminder,
                    count: reminderCount,
                    maxWidth: 168
                )
                .layoutPriority(1)

                Spacer(minLength: 4)

                rightStatusBadge(
                    runningCount: runningCount,
                    hasWorking: hasWorking,
                    pendingCount: pendingCount,
                    retainedCount: retainedCount
                )
            }
            .padding(.horizontal, 12)
        } else {
            ZStack {
                HStack(spacing: 8) {
                    companyLogosRow(companies: companies)

                    Spacer(minLength: 8)

                    rightStatusBadge(
                        runningCount: runningCount,
                        hasWorking: hasWorking,
                        pendingCount: pendingCount,
                        retainedCount: retainedCount
                    )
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
}
