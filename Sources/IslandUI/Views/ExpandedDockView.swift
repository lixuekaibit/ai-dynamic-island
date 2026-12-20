import IslandCore
import SwiftUI

struct ExpandedDockView: View {
    let store: IslandStore
    let activeTab: DockTab
    let callbacks: IslandActionCallbacks

    @Namespace private var tabNamespace

    var body: some View {
        VStack(spacing: 10) {
            headerBar

            tabBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            footerBar
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(DockTab.allCases, id: \.self) { tab in
                    tabButton(for: tab)
                }
            }
            .padding(2.5)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.12))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.65)
            )

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                Text(store.isAgySocketConnected ? "agy Socket 已连接" : "等待 agy 连接")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(
                        store.isAgySocketConnected
                            ? IslandPalette.emerald
                            : Color.white.opacity(0.42)
                    )
                    .lineLimit(1)
            }
        }
    }

    private func tabButton(for tab: DockTab) -> some View {
        let isSelected = activeTab == tab
        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                store.selectTab(tab)
            }
        } label: {
            HStack(spacing: 4) {
                Text(tabTitle(for: tab))
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.62))
                    .lineLimit(1)

                if tab == .approvals && store.pendingApprovalCount > 0 && !isSelected {
                    Circle()
                        .fill(IslandPalette.amber)
                        .frame(width: 5, height: 5)
                } else if tab == .extensions && !store.extensionNotices.isEmpty && !isSelected {
                    Circle()
                        .fill(IslandPalette.geminiBlue)
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background {
                if isSelected {
                    Capsule()
                        .fill(Color.white.opacity(0.20))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
                        )
                        .matchedGeometryEffect(id: "dock-tab-pill", in: tabNamespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func tabTitle(for tab: DockTab) -> String {
        switch tab {
        case .running:
            return "运行中 \(store.visibleRunningAgents.count)"
        case .approvals:
            return "审批 \(store.pendingApprovalCount)"
        case .extensions:
            return "提醒扩展"
        }
    }

    @ViewBuilder
    private var tabBody: some View {
        switch activeTab {
        case .running:
            runningTabContent
        case .approvals:
            approvalsTabContent
        case .extensions:
            extensionsTabContent
        }
    }

    private var runningTabContent: some View {
        let agents = store.visibleRunningAgents
        return Group {
            if agents.isEmpty {
                emptyState(
                    symbol: "sparkles",
                    text: "当前没有运行中的 AI 或 Agent"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(agents) { agent in
                            AgentRowTile(agent: agent) {
                                callbacks.onFocusAgent(agent)
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var approvalsTabContent: some View {
        let queue = store.approvalQueue
        return Group {
            if queue.isEmpty {
                emptyState(
                    symbol: "checkmark.shield",
                    text: "暂无待审批任务"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(queue) { request in
                            QueuedApprovalRowTile(request: request) {
                                _ = store.enqueueApproval(request)
                                _ = store.advanceAlertPeekToApproval(requestID: request.id)
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var extensionsTabContent: some View {
        let notices = store.extensionNotices
        return Group {
            if notices.isEmpty {
                emptyState(
                    symbol: "puzzlepiece.extension",
                    text: "预留提醒扩展槽位 · 可通过本地 Socket 接入"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(notices) { notice in
                            ExtensionNoticeRowTile(
                                notice: notice,
                                onAction: {
                                    callbacks.onExtensionAction(notice)
                                },
                                onDismiss: {
                                    callbacks.onDismissNotice(notice.id)
                                    store.dismissExtensionNotice(id: notice.id)
                                }
                            )
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func emptyState(symbol: String, text: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.32))
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.48))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        Text("仅展示当前运行实例 · agy 深度集成")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.58))
            .lineLimit(1)
    }
}

private struct AgentRowTile: View {
    let agent: AgentInstance
    let onFocus: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            CompanyLogoBadgeView(
                size: 28,
                company: agent.company,
                amberAlert: agent.status == .waitingApproval,
                showActiveRing: agent.isDeepIntegrated && agent.status.isLiveRunning
            )

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(agent.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .lineLimit(1)

                    statusDot(for: agent.status)
                }

                Text(agent.subtitle)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.70))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button(action: onFocus) {
                Text(agent.quickActionLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.90))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
            }
            .buttonStyle(
                IslandPillButtonStyle(
                    normalFill: Color.white.opacity(isHovered ? 0.14 : 0.10),
                    pressedFill: Color.white.opacity(0.22),
                    borderColor: Color.white.opacity(0.14)
                )
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.white.opacity(isHovered ? 0.14 : 0.095))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(rowBorderColor, lineWidth: 0.75)
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var rowBorderColor: Color {
        if agent.status.isWorking {
            return IslandPalette.geminiBlue.opacity(isHovered ? 0.46 : 0.32)
        }
        return Color.white.opacity(isHovered ? 0.22 : 0.15)
    }

    @ViewBuilder
    private func statusDot(for status: AgentRunStatus) -> some View {
        let color = IslandPalette.statusDotColor(for: status)
        let hasHalo = status.isWorking || status == .waitingApproval

        ZStack {
            if hasHalo {
                Circle()
                    .fill(color.opacity(0.28))
                    .frame(width: 11, height: 11)
            }
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
                .shadow(color: hasHalo ? color.opacity(0.55) : .clear, radius: 3)
        }
        .frame(width: 11, height: 11)
        .help(status.badgeLabel)
        .accessibilityLabel(status.badgeLabel)
    }
}

private struct QueuedApprovalRowTile: View {
    let request: ApprovalRequest
    let onOpen: () -> Void
    @State private var isHovered = false

    var body: some View {
        let riskStyle = IslandPalette.riskStyle(for: request.riskLevel)
        Button(action: onOpen) {
            HStack(spacing: 10) {
                CompanyLogoBadgeView(
                    size: 26,
                    company: request.company,
                    amberAlert: true
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("\(request.agentName) · \(request.toolName)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.94))
                            .lineLimit(1)

                        Text(request.riskLevel.localizedBadge)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(riskStyle.foreground)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(riskStyle.background))
                    }

                    Text("$ \(request.commandPreview)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.58))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(IslandPalette.amber.opacity(0.85))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(IslandPalette.amber.opacity(isHovered ? 0.12 : 0.075))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(IslandPalette.amber.opacity(isHovered ? 0.42 : 0.25), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct ExtensionNoticeRowTile: View {
    let notice: ExtensionNotice
    let onAction: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        let badgeStyle = IslandPalette.noticeBadgeStyle(for: notice.style, priority: notice.priority)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                CompanyLogoBadgeView(
                    size: 24,
                    company: notice.company,
                    amberAlert: notice.style == .warning || (notice.style == .info && notice.priority == .urgent)
                )

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(notice.badgeText ?? notice.source)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(badgeStyle.foreground)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(badgeStyle.background))
                            .overlay(Capsule().strokeBorder(badgeStyle.border, lineWidth: 0.6))

                        Text(notice.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.94))
                            .lineLimit(1)
                    }

                    Text(notice.body)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.58))
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }

            if let label = notice.actionLabel, !label.isEmpty {
                HStack {
                    Spacer()
                    Button(action: onAction) {
                        Text(label)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(IslandPillButtonStyle())
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(rowBackgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(rowBorderColor, lineWidth: 0.75)
        )
    }

    private var rowBackgroundColor: Color {
        switch notice.style {
        case .completion:
            return IslandPalette.emerald.opacity(0.06)
        case .error:
            return IslandPalette.softRed.opacity(0.07)
        case .warning:
            return IslandPalette.amber.opacity(0.06)
        case .info:
            return Color.white.opacity(0.058)
        }
    }

    private var rowBorderColor: Color {
        switch notice.style {
        case .completion:
            return IslandPalette.emerald.opacity(0.22)
        case .error:
            return IslandPalette.softRed.opacity(0.24)
        case .warning:
            return IslandPalette.amber.opacity(0.22)
        case .info:
            return Color.white.opacity(0.09)
        }
    }
}
