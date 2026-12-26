import AppKit
import IslandCore
import SwiftUI

struct ExpandedDockView: View {
    let store: IslandStore
    let activeTab: DockTab
    let callbacks: IslandActionCallbacks
    let translationViewModel: TranslationViewModel

    @Namespace private var tabNamespace
    @State private var selectedNoticeID: String?
    @State private var selectedRetainedApprovalID: String?

    var body: some View {
        VStack(spacing: 9) {
            headerBar

            Rectangle()
                .fill(IslandPalette.separatorGradient)
                .frame(height: 0.75)

            tabBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            footerBar
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            syncFocusedNotice(store.focusedNoticeID)
        }
        .onChange(of: store.focusedNoticeID) { _, newID in
            syncFocusedNotice(newID)
        }
        .onChange(of: activeTab) { _, newTab in
            if newTab != .unhandled {
                selectedNoticeID = nil
                selectedRetainedApprovalID = nil
                store.clearFocusedNotice()
            }
        }
        .onChange(of: store.unhandledNotices) { _, notices in
            if let currentID = selectedNoticeID,
               !notices.contains(where: { $0.id == currentID }) {
                selectedNoticeID = nil
                if store.focusedNoticeID == currentID {
                    store.clearFocusedNotice()
                }
            }
        }
        .onChange(of: store.retainedApprovals) { _, retained in
            if let currentID = selectedRetainedApprovalID,
               !retained.contains(where: { $0.id == currentID }) {
                selectedRetainedApprovalID = nil
            }
        }
    }

    private func syncFocusedNotice(_ focusedID: String?) {
        guard let focusedID else { return }
        selectedRetainedApprovalID = nil
        selectedNoticeID = focusedID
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
                    .fill(IslandPalette.panelBottom.opacity(0.85))
            )
            .overlay(
                Capsule()
                    .strokeBorder(IslandPalette.cardBorder.opacity(0.55), lineWidth: 0.7)
            )

            Spacer(minLength: 6)

            HStack(spacing: 5) {
                Circle()
                    .fill(store.isAgySocketConnected ? IslandPalette.skyAccent : IslandPalette.textTertiary)
                    .frame(width: 5.5, height: 5.5)
                    .shadow(
                        color: store.isAgySocketConnected ? IslandPalette.skyAccent.opacity(0.75) : .clear,
                        radius: 3
                    )

                Text(store.isAgySocketConnected ? "agy 已连接" : "等待 agy")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(
                        store.isAgySocketConnected
                            ? IslandPalette.skyAccent
                            : IslandPalette.textTertiary
                    )
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(IslandPalette.badgeFillBottom.opacity(0.92))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        store.isAgySocketConnected
                            ? IslandPalette.badgeBorder.opacity(0.72)
                            : IslandPalette.cardBorder.opacity(0.45),
                        lineWidth: 0.7
                    )
            )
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
                    .foregroundStyle(isSelected ? IslandPalette.textPrimary : IslandPalette.textSecondary)
                    .lineLimit(1)

                if tab == .unhandled && store.totalUnhandledCount > 0 && !isSelected {
                    Circle()
                        .fill(
                            (store.pendingApprovalCount > 0 || store.retainedApprovalCount > 0)
                                ? IslandPalette.amber
                                : IslandPalette.skyAccent
                        )
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background {
                if isSelected {
                    Capsule()
                        .fill(IslandPalette.primaryGlowButtonGradient)
                        .overlay(
                            Capsule()
                                .strokeBorder(IslandPalette.primaryGlowButtonBorder, lineWidth: 0.75)
                        )
                        .shadow(color: IslandPalette.panelTopRightGlowCore.opacity(0.35), radius: 5, y: 1)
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
        case .translate:
            return "实时翻译"
        case .unhandled:
            let count = store.totalUnhandledCount
            return count > 0 ? "未处理 \(count)" : "未处理"
        }
    }

    @ViewBuilder
    private var tabBody: some View {
        switch activeTab {
        case .running:
            runningTabContent
        case .translate:
            RealtimeTranslateView(viewModel: translationViewModel)
        case .unhandled:
            unhandledTabContent
        }
    }

    private var runningTabContent: some View {
        let tree = store.visibleAgentTree
        return Group {
            if tree.isEmpty {
                emptyState(
                    symbol: "sparkles",
                    title: "当前没有运行中的 AI 或 Agent",
                    subtitle: "检测到本地 AI 应用或 agy 会话后自动显示"
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(tree) { node in
                            AgentTreeCardView(node: node) {
                                callbacks.onFocusAgent(node.agent)
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                    .padding(.vertical, 1)
                    .animation(.spring(response: 0.28, dampingFraction: 0.84), value: tree)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var unhandledTabContent: some View {
        let queue = store.approvalQueue
        let retained = store.retainedApprovals
        let notices = store.unhandledNotices
        let selectedRetained = selectedRetainedApprovalID.flatMap { id in
            retained.first(where: { $0.id == id })
        }
        let activeNoticeID = selectedNoticeID ?? store.focusedNoticeID
        let selectedNotice = activeNoticeID.flatMap { id in
            notices.first(where: { $0.id == id })
        }

        return Group {
            if let detailTask = selectedRetained {
                RetainedApprovalDetailView(
                    task: detailTask,
                    onBack: {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                            selectedRetainedApprovalID = nil
                        }
                    },
                    onPreApproveSimilar: {
                        _ = store.preApproveSimilarForRetained(id: detailTask.id)
                    },
                    onFocusTerminal: {
                        callbacks.onFocusApproval(detailTask.request)
                    },
                    onMarkHandled: {
                        store.dismissRetainedApproval(id: detailTask.id)
                        selectedRetainedApprovalID = nil
                    }
                )
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else if let detailNotice = selectedNotice {
                UnhandledNoticeDetailView(
                    notice: detailNotice,
                    onBack: {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                            selectedNoticeID = nil
                            store.clearFocusedNotice()
                        }
                    },
                    onAction: {
                        callbacks.onExtensionAction(detailNotice)
                        store.dismissExtensionNotice(id: detailNotice.id)
                        selectedNoticeID = nil
                        store.clearFocusedNotice()
                    },
                    onMarkHandled: {
                        callbacks.onDismissNotice(detailNotice.id)
                        store.dismissExtensionNotice(id: detailNotice.id)
                        selectedNoticeID = nil
                        store.clearFocusedNotice()
                    }
                )
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else if queue.isEmpty && retained.isEmpty && notices.isEmpty {
                emptyState(
                    symbol: "checkmark.seal",
                    title: "暂无未处理事项",
                    subtitle: "实时待审批、离开保留任务与提醒将汇总在此"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        if !queue.isEmpty {
                            liveApprovalSectionHeader(queueCount: queue.count)

                            ForEach(queue) { request in
                                QueuedApprovalRowTile(request: request) {
                                    _ = store.openApproval(id: request.id)
                                }
                            }
                        }

                        if !retained.isEmpty {
                            sectionHeader(
                                title: "离开保留 · \(retained.count)",
                                accent: IslandPalette.amber,
                                secondaryDotAccent: IslandPalette.skyAccent,
                                trailingActionTitle: "清空保留",
                                onTrailingAction: {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        store.clearRetainedApprovals()
                                        selectedRetainedApprovalID = nil
                                    }
                                }
                            )
                            .padding(.top, queue.isEmpty ? 0 : 4)

                            ForEach(retained) { task in
                                RetainedApprovalRowTile(
                                    task: task,
                                    onSelect: {
                                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                                            selectedNoticeID = nil
                                            store.clearFocusedNotice()
                                            selectedRetainedApprovalID = task.id
                                        }
                                    },
                                    onDismiss: {
                                        store.dismissRetainedApproval(id: task.id)
                                    }
                                )
                            }
                        }

                        if !notices.isEmpty {
                            sectionHeader(
                                title: "未处理提醒 · \(notices.count)",
                                accent: IslandPalette.skyAccent,
                                trailingActionTitle: "清空提醒",
                                onTrailingAction: {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        store.clearUnhandledNotices()
                                        selectedNoticeID = nil
                                        store.clearFocusedNotice()
                                    }
                                }
                            )
                            .padding(.top, (queue.isEmpty && retained.isEmpty) ? 0 : 4)

                            ForEach(notices) { notice in
                                UnhandledNoticeRowTile(
                                    notice: notice,
                                    onSelect: {
                                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                                            selectedRetainedApprovalID = nil
                                            selectedNoticeID = notice.id
                                        }
                                    },
                                    onDismiss: {
                                        callbacks.onDismissNotice(notice.id)
                                        store.dismissExtensionNotice(id: notice.id)
                                    }
                                )
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.hidden)
                .transition(.opacity)
            }
        }
    }

    private func liveApprovalSectionHeader(queueCount: Int) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(IslandPalette.amber)
                .frame(width: 5, height: 5)
            Text("实时待审批 · \(queueCount)")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(IslandPalette.amber.opacity(0.94))

            Spacer()

            if queueCount > 1 {
                HStack(spacing: 5) {
                    Button {
                        _ = store.resolveAllPendingApprovals(
                            decision: .deny,
                            reason: "用户在未处理队列批量拒绝"
                        )
                    } label: {
                        Text("全部拒绝")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(IslandPalette.coralRed)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(
                        IslandPillButtonStyle(borderColor: IslandPalette.softRed.opacity(0.45))
                    )

                    Button {
                        _ = store.resumePendingApprovals()
                    } label: {
                        Text("开始审批")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(IslandPalette.amber)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(
                        IslandPillButtonStyle(borderColor: IslandPalette.amber.opacity(0.48))
                    )
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private func sectionHeader(
        title: String,
        accent: Color,
        secondaryDotAccent: Color? = nil,
        trailingActionTitle: String?,
        onTrailingAction: (() -> Void)?
    ) -> some View {
        HStack(spacing: 6) {
            if let secondaryDotAccent {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [accent, secondaryDotAccent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 5.5, height: 5.5)
            } else {
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
            }
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle((secondaryDotAccent ?? accent).opacity(0.92))

            Spacer()

            if let trailingActionTitle, let onTrailingAction {
                Button(action: onTrailingAction) {
                    Text(trailingActionTitle)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(IslandPalette.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                }
                .buttonStyle(IslandPillButtonStyle(borderColor: IslandPalette.cardBorder.opacity(0.5)))
            }
        }
        .padding(.horizontal, 2)
    }

    private func emptyState(symbol: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(IslandPalette.skyAccent.opacity(0.55))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(IslandPalette.textPrimary.opacity(0.84))
            Text(subtitle)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(IslandPalette.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        HStack {
            Text(footerStatusText)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(IslandPalette.textTertiary)
                .lineLimit(1)
            Spacer()
            Text(footerRightTag)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(IslandPalette.cyanMuted.opacity(0.85))
                .lineLimit(1)
        }
    }

    private var footerStatusText: String {
        switch activeTab {
        case .running:
            return "仅展示当前运行实例 · 三级树状态聚合"
        case .translate:
            return "Google 翻译 · 中英双向实时互译"
        case .unhandled:
            if selectedRetainedApprovalID != nil {
                return "离开期间保留的审批 · 可聚焦终端或预设同类放行"
            }
            if (selectedNoticeID ?? store.focusedNoticeID) != nil {
                return "未处理信息详情"
            }
            return "点击实时审批处理，或查看离开保留与提醒详情"
        }
    }

    private var footerRightTag: String {
        switch activeTab {
        case .running:
            return "LIVE · \(store.visibleRunningAgents.count)"
        case .translate:
            return "EN ⇄ ZH"
        case .unhandled:
            return "QUEUE · \(store.totalUnhandledCount)"
        }
    }
}

private struct AgentTreeCardView: View {
    let node: AgentTreeNode
    let onFocus: () -> Void

    @State private var isHovered = false
    @State private var isCollapsed = false
    @State private var expandedSubagentParents: Set<String> = []

    private static let level1StemX: CGFloat = 14
    private static let level1ArmEndX: CGFloat = 25
    private static let level2Leading: CGFloat = 28
    private static let level2IndicatorWidth: CGFloat = 18
    private static let level3StemX: CGFloat = 37
    private static let level3ArmEndX: CGFloat = 47
    private static let level3Leading: CGFloat = 50
    private static let maxVisibleSubagents = 3

    var body: some View {
        let hasConversations = !node.conversations.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            level1HeaderRow(hasConversations: hasConversations)

            if hasConversations && !isCollapsed {
                conversationTreeSection
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 7)
        .padding(.bottom, (hasConversations && !isCollapsed) ? 6 : 7)
        .background(
            OceanCardSurface(
                cornerRadius: 13,
                isHovered: isHovered,
                showBottomGlow: node.agent.status.isWorking || isHovered,
                accentBorder: rowBorderColor
            )
        )
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: node)
    }

    private func level1HeaderRow(hasConversations: Bool) -> some View {
        let agent = node.agent
        return HStack(spacing: 10) {
            Group {
                if hasConversations {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            isCollapsed.toggle()
                        }
                    } label: {
                        headerLeadingContent(agent: agent, showChevron: true)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isCollapsed ? "展开 \(agent.name) 会话树" : "收起 \(agent.name) 会话树")
                } else {
                    headerLeadingContent(agent: agent, showChevron: false)
                }
            }

            Button(action: onFocus) {
                Text(actionButtonTitle)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(IslandPalette.skyAccent)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(width: 80)
            }
            .buttonStyle(IslandPillButtonStyle(isHighlighted: isHovered))
            .accessibilityLabel(actionButtonTitle)
        }
    }

    private func headerLeadingContent(agent: AgentInstance, showChevron: Bool) -> some View {
        HStack(spacing: 10) {
            CompanyLogoBadgeView(
                size: 28,
                company: agent.company,
                amberAlert: agent.status == .waitingApproval,
                showActiveRing: agent.isDeepIntegrated && agent.status.isLiveRunning
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5.5) {
                    Text(agent.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(IslandPalette.textPrimary)
                        .lineLimit(1)
                        .layoutPriority(1)

                    if agent.status.isWorking {
                        MiniWorkingPulseView(isAnimating: true)
                            .fixedSize()
                    } else {
                        statusDot(for: agent.status, size: 6.5, haloSize: 11)
                            .fixedSize()
                    }

                    if let summaryPill = summaryPillSpec {
                        compactPill(
                            text: summaryPill.text,
                            foreground: summaryPill.foreground,
                            background: summaryPill.background,
                            border: summaryPill.border
                        )
                        .fixedSize()
                    }

                    if showChevron {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(IslandPalette.textTertiary)
                            .frame(width: 10, height: 10)
                            .fixedSize()
                    }
                }

                Text(agent.subtitle)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(IslandPalette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 6)
        }
    }

    private var conversationTreeSection: some View {
        let conversations = node.conversations
        let firstBranchColor = branchColor(for: conversations[0].status)

        return VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(IslandPalette.cardBorder.opacity(0.32))
                .frame(height: 0.6)
                .padding(.top, 5)

            Color.clear
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    VerticalTrunkShape(stemX: Self.level1StemX)
                        .stroke(firstBranchColor, style: StrokeStyle(lineWidth: 1.0, lineCap: .butt))
                        .allowsHitTesting(false)
                }

            ForEach(Array(conversations.enumerated()), id: \.element.id) { index, conv in
                let isLastConv = index == conversations.count - 1
                let nextBranchColor = isLastConv ? nil : branchColor(for: conversations[index + 1].status)

                VStack(alignment: .leading, spacing: 0) {
                    conversationRow(
                        conv: conv,
                        isLastConv: isLastConv,
                        lowerTrunkColor: nextBranchColor
                    )

                    if !conv.subagents.isEmpty {
                        subagentSection(
                            for: conv,
                            outerTrunkColor: nextBranchColor
                        )
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func conversationRow(
        conv: AgentConversationNode,
        isLastConv: Bool,
        lowerTrunkColor: Color?
    ) -> some View {
        HStack(spacing: 5.5) {
            Group {
                if conv.status.isWorking {
                    MiniWorkingPulseView(isAnimating: true)
                        .scaleEffect(0.82)
                } else {
                    statusDot(for: conv.status, size: 6, haloSize: 10)
                }
            }
            .frame(width: Self.level2IndicatorWidth, height: 11)
            .fixedSize()

            conversationRoleBadge(for: conv)
                .fixedSize()

            Text(conv.title)
                .font(.system(size: 10.5, weight: conv.isCurrent ? .semibold : .medium))
                .foregroundStyle(conv.isCurrent ? IslandPalette.textPrimary : IslandPalette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            conversationTrailingStatus(for: conv.status)
                .fixedSize()
        }
        .padding(.leading, Self.level2Leading)
        .padding(.vertical, 3)
        .frame(minHeight: 24)
        .background {
            TreeRowConnector(
                stemX: Self.level1StemX,
                endX: Self.level1ArmEndX,
                color: branchColor(for: conv.status),
                lowerTrunkColor: isLastConv ? nil : lowerTrunkColor,
                lineWidth: 1.0,
                connectsDown: !isLastConv,
                elbowRadius: 4.0
            )
        }
    }

    private func subagentSection(
        for conv: AgentConversationNode,
        outerTrunkColor: Color?
    ) -> some View {
        let subagents = conv.subagents
        let hasOverflow = subagents.count > Self.maxVisibleSubagents
        let isExpanded = expandedSubagentParents.contains(conv.id)
        let displayedSubagents = (hasOverflow && !isExpanded)
            ? Array(subagents.prefix(Self.maxVisibleSubagents))
            : subagents
        let totalRows = displayedSubagents.count + (hasOverflow ? 1 : 0)

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(displayedSubagents.enumerated()), id: \.element.id) { idx, sub in
                let isLastSubRow = (idx == totalRows - 1)
                let nextSubColor: Color? = {
                    guard !isLastSubRow else { return nil }
                    if idx + 1 < displayedSubagents.count {
                        return subagentBranchColor(for: displayedSubagents[idx + 1].status)
                    }
                    return IslandPalette.wavePurple.opacity(0.50)
                }()

                subagentRow(
                    sub: sub,
                    isLastSubRow: isLastSubRow,
                    lowerTrunkColor: nextSubColor,
                    outerTrunkColor: outerTrunkColor
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if hasOverflow {
                let hiddenCount = subagents.count - Self.maxVisibleSubagents
                subagentOverflowRow(
                    parentID: conv.id,
                    hiddenCount: hiddenCount,
                    isExpanded: isExpanded,
                    outerTrunkColor: outerTrunkColor
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func subagentRow(
        sub: AgentSubagentNode,
        isLastSubRow: Bool,
        lowerTrunkColor: Color?,
        outerTrunkColor: Color?
    ) -> some View {
        HStack(spacing: 5) {
            Group {
                if sub.status.isWorking {
                    MiniWorkingPulseView(isAnimating: true)
                        .scaleEffect(0.72)
                } else if sub.status == .waitingApproval {
                    statusDot(for: .waitingApproval, size: 5.5, haloSize: 9.5)
                } else {
                    statusDot(for: sub.status, size: 5, haloSize: 8.5)
                }
            }
            .frame(width: 16, height: 11)
            .fixedSize()

            compactPill(
                text: "子任务",
                foreground: IslandPalette.wavePurple,
                background: IslandPalette.wavePurple.opacity(0.15),
                border: IslandPalette.wavePurple.opacity(0.42),
                fontSize: 8.5
            )
            .fixedSize()

            Text(sub.title)
                .font(.system(size: 9.8, weight: .medium))
                .foregroundStyle(IslandPalette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if sub.status == .waitingApproval {
                Text("待审批")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(IslandPalette.amber)
                    .fixedSize()
            }
        }
        .padding(.leading, Self.level3Leading)
        .frame(height: 21)
        .background {
            ZStack {
                if let outerTrunkColor {
                    VerticalTrunkShape(stemX: Self.level1StemX)
                        .stroke(outerTrunkColor, style: StrokeStyle(lineWidth: 1.0, lineCap: .butt))
                        .allowsHitTesting(false)
                }

                TreeRowConnector(
                    stemX: Self.level3StemX,
                    endX: Self.level3ArmEndX,
                    color: subagentBranchColor(for: sub.status),
                    lowerTrunkColor: isLastSubRow ? nil : lowerTrunkColor,
                    lineWidth: 0.9,
                    connectsDown: !isLastSubRow,
                    elbowRadius: 3.5
                )
            }
        }
    }

    private func subagentOverflowRow(
        parentID: String,
        hiddenCount: Int,
        isExpanded: Bool,
        outerTrunkColor: Color?
    ) -> some View {
        HStack(spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                    if isExpanded {
                        expandedSubagentParents.remove(parentID)
                    } else {
                        expandedSubagentParents.insert(parentID)
                    }
                }
            } label: {
                compactPill(
                    text: isExpanded ? "收起子任务" : "其余 \(hiddenCount) 个子任务",
                    foreground: IslandPalette.wavePurple.opacity(0.95),
                    background: IslandPalette.wavePurple.opacity(0.11),
                    border: IslandPalette.wavePurple.opacity(0.36),
                    fontSize: 8.8
                )
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)
        }
        .padding(.leading, Self.level3Leading)
        .frame(height: 21)
        .background {
            ZStack {
                if let outerTrunkColor {
                    VerticalTrunkShape(stemX: Self.level1StemX)
                        .stroke(outerTrunkColor, style: StrokeStyle(lineWidth: 1.0, lineCap: .butt))
                        .allowsHitTesting(false)
                }

                TreeRowConnector(
                    stemX: Self.level3StemX,
                    endX: Self.level3ArmEndX,
                    color: IslandPalette.wavePurple.opacity(0.50),
                    lowerTrunkColor: nil,
                    lineWidth: 0.9,
                    connectsDown: false,
                    elbowRadius: 3.5
                )
            }
        }
    }

    @ViewBuilder
    private func conversationRoleBadge(for conv: AgentConversationNode) -> some View {
        if conv.isCurrent {
            compactPill(
                text: "当前",
                foreground: IslandPalette.emeraldDot,
                background: IslandPalette.emeraldDot.opacity(0.14),
                border: IslandPalette.emeraldDot.opacity(0.38)
            )
        } else if conv.status == .waitingApproval {
            compactPill(
                text: "待审批",
                foreground: IslandPalette.amber,
                background: IslandPalette.amber.opacity(0.15),
                border: IslandPalette.amber.opacity(0.42)
            )
        } else {
            compactPill(
                text: "后台",
                foreground: IslandPalette.skyAccent,
                background: IslandPalette.badgeFillTop.opacity(0.95),
                border: IslandPalette.badgeBorder.opacity(0.68)
            )
        }
    }

    @ViewBuilder
    private func conversationTrailingStatus(for status: AgentRunStatus) -> some View {
        if status == .waitingApproval {
            Text("待审批")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(IslandPalette.amber)
        } else if status.isWorking {
            Text("working")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(IslandPalette.skyAccent)
        } else {
            Text("空闲")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(IslandPalette.textTertiary)
        }
    }

    private func compactPill(
        text: String,
        foreground: Color,
        background: Color,
        border: Color,
        fontSize: CGFloat = 9
    ) -> some View {
        Text(text)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(background))
            .overlay(Capsule().strokeBorder(border, lineWidth: 0.6))
            .lineLimit(1)
    }

    private var summaryPillSpec: (text: String, foreground: Color, background: Color, border: Color)? {
        let convCount = node.conversations.count
        let subCount = node.conversations.reduce(0) { $0 + $1.subagents.count }

        if convCount > 1 && subCount > 0 {
            return (
                text: "\(convCount) 对话 · \(subCount) 子任务",
                foreground: IslandPalette.skyAccent,
                background: IslandPalette.badgeFillTop.opacity(0.95),
                border: IslandPalette.badgeBorder.opacity(0.68)
            )
        }
        if convCount > 1 {
            return (
                text: "\(convCount) 对话",
                foreground: IslandPalette.skyAccent,
                background: IslandPalette.badgeFillTop.opacity(0.95),
                border: IslandPalette.badgeBorder.opacity(0.68)
            )
        }
        if subCount > 0 {
            return (
                text: "\(subCount) 子任务",
                foreground: IslandPalette.wavePurple,
                background: IslandPalette.wavePurple.opacity(0.15),
                border: IslandPalette.wavePurple.opacity(0.42)
            )
        }
        if node.isAgentView {
            return (
                text: "agentview",
                foreground: IslandPalette.cyanMuted,
                background: IslandPalette.cobaltPillLeft.opacity(0.85),
                border: IslandPalette.cobaltPillBorder.opacity(0.48)
            )
        }
        return nil
    }

    private var actionButtonTitle: String {
        if let badge = node.agent.terminalInfo?.displayBadge {
            return badge
        }
        return node.agent.quickActionLabel
    }

    private var rowBorderColor: Color {
        if node.agent.status == .waitingApproval {
            return IslandPalette.amber.opacity(isHovered ? 0.72 : 0.48)
        }
        if node.agent.status.isWorking {
            return IslandPalette.skyAccent.opacity(isHovered ? 0.65 : 0.42)
        }
        return IslandPalette.cardBorder.opacity(isHovered ? 0.72 : 0.48)
    }

    private func branchColor(for status: AgentRunStatus) -> Color {
        if status == .waitingApproval {
            return IslandPalette.amber.opacity(0.65)
        }
        if status.isWorking || status == .active {
            return IslandPalette.skyAccent.opacity(0.55)
        }
        return IslandPalette.cardBorder.opacity(0.65)
    }

    private func subagentBranchColor(for status: AgentRunStatus) -> Color {
        if status == .waitingApproval {
            return IslandPalette.amber.opacity(0.65)
        }
        return IslandPalette.wavePurple.opacity(0.50)
    }

    @ViewBuilder
    private func statusDot(
        for status: AgentRunStatus,
        size: CGFloat,
        haloSize: CGFloat
    ) -> some View {
        let color = IslandPalette.statusDotColor(for: status)
        let hasHalo = status == .waitingApproval || status == .active

        ZStack {
            if hasHalo {
                Circle()
                    .fill(color.opacity(0.28))
                    .frame(width: haloSize, height: haloSize)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .shadow(color: hasHalo ? color.opacity(0.55) : .clear, radius: 3)
        }
        .frame(width: haloSize, height: haloSize)
        .help(status.badgeLabel)
        .accessibilityLabel(status.badgeLabel)
    }
}

private struct TreeRowConnector: View {
    let stemX: CGFloat
    let endX: CGFloat
    let color: Color
    var lowerTrunkColor: Color? = nil
    var lineWidth: CGFloat = 1.0
    var connectsDown: Bool = false
    var elbowRadius: CGFloat = 4.0

    var body: some View {
        ZStack {
            if connectsDown {
                UpperBranchShape(stemX: stemX, endX: endX)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt, lineJoin: .round))

                LowerTrunkShape(stemX: stemX)
                    .stroke(
                        lowerTrunkColor ?? color,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt)
                    )
            } else {
                ElbowBranchShape(stemX: stemX, endX: endX, elbowRadius: elbowRadius)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
    }
}

private struct VerticalTrunkShape: Shape {
    let stemX: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: stemX, y: rect.minY))
        path.addLine(to: CGPoint(x: stemX, y: rect.maxY))
        return path
    }
}

private struct UpperBranchShape: Shape {
    let stemX: CGFloat
    let endX: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let midY = rect.midY
        path.move(to: CGPoint(x: stemX, y: rect.minY))
        path.addLine(to: CGPoint(x: stemX, y: midY))
        path.addLine(to: CGPoint(x: endX, y: midY))
        return path
    }
}

private struct LowerTrunkShape: Shape {
    let stemX: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: stemX, y: rect.midY))
        path.addLine(to: CGPoint(x: stemX, y: rect.maxY))
        return path
    }
}

private struct ElbowBranchShape: Shape {
    let stemX: CGFloat
    let endX: CGFloat
    let elbowRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let midY = rect.midY
        let maxR = max(0, min(elbowRadius, endX - stemX, midY - rect.minY))
        path.move(to: CGPoint(x: stemX, y: rect.minY))
        path.addLine(to: CGPoint(x: stemX, y: midY - maxR))
        path.addQuadCurve(
            to: CGPoint(x: stemX + maxR, y: midY),
            control: CGPoint(x: stemX, y: midY)
        )
        path.addLine(to: CGPoint(x: endX, y: midY))
        return path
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
                            .foregroundStyle(IslandPalette.textPrimary)
                            .lineLimit(1)

                        Text(request.riskLevel.localizedBadge)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(riskStyle.foreground)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(riskStyle.background))
                            .overlay(Capsule().strokeBorder(riskStyle.border, lineWidth: 0.6))
                    }

                    Text("$ \(request.commandPreview)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(IslandPalette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = request.remainingSeconds(at: context.date)
                        let isUrgent = remaining <= 15
                        Text("剩余 \(IslandPalette.formatRemainingCountdown(remaining))")
                            .font(.system(size: 9, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(isUrgent ? IslandPalette.coralRed : IslandPalette.textSecondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(isUrgent ? IslandPalette.softRed.opacity(0.16) : IslandPalette.panelBottom.opacity(0.72))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        isUrgent ? IslandPalette.softRed.opacity(0.42) : IslandPalette.cardBorder.opacity(0.42),
                                        lineWidth: 0.6
                                    )
                            )
                    }

                    HStack(spacing: 3) {
                        Text("审批")
                            .font(.system(size: 10, weight: .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(IslandPalette.amber)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                OceanCardSurface(
                    cornerRadius: 13,
                    isHovered: isHovered,
                    showBottomGlow: false,
                    accentBorder: IslandPalette.amber.opacity(isHovered ? 0.62 : 0.36)
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(IslandPalette.amber.opacity(isHovered ? 0.08 : 0.04))
                    .allowsHitTesting(false)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

private struct RetainedApprovalRowTile: View {
    let task: RetainedApprovalTask
    let onSelect: () -> Void
    let onDismiss: () -> Void
    @State private var isHovered = false

    var body: some View {
        let request = task.request

        HStack(spacing: 8) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    CompanyLogoBadgeView(
                        size: 26,
                        company: request.company,
                        amberAlert: !task.policyPreApproved
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text("\(request.agentName) · \(request.toolName)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(IslandPalette.textPrimary)
                                .lineLimit(1)

                            Text(task.reason.shortBadge)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(IslandPalette.amber)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(IslandPalette.amber.opacity(0.14)))
                                .overlay(Capsule().strokeBorder(IslandPalette.amber.opacity(0.38), lineWidth: 0.6))

                            if task.policyPreApproved {
                                Text("已预设放行")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(IslandPalette.emerald)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(IslandPalette.emerald.opacity(0.14)))
                                    .overlay(Capsule().strokeBorder(IslandPalette.emerald.opacity(0.40), lineWidth: 0.6))
                            }
                        }

                        Text("$ \(request.commandPreview)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(IslandPalette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(IslandPalette.skyAccent.opacity(isHovered ? 0.95 : 0.55))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(IslandPalette.textSecondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(IslandPalette.cobaltPillLeft.opacity(0.85)))
                    .overlay(Circle().strokeBorder(IslandPalette.cobaltPillBorder.opacity(0.45), lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .help("标记为已处理")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            OceanCardSurface(
                cornerRadius: 13,
                isHovered: isHovered,
                showBottomGlow: isHovered,
                accentBorder: rowBorderColor
            )
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var rowBorderColor: Color {
        if task.policyPreApproved {
            return IslandPalette.emerald.opacity(isHovered ? 0.62 : 0.36)
        }
        return IslandPalette.amber.opacity(isHovered ? 0.52 : 0.30)
    }
}

private struct RetainedApprovalDetailView: View {
    let task: RetainedApprovalTask
    let onBack: () -> Void
    let onPreApproveSimilar: () -> Void
    let onFocusTerminal: () -> Void
    let onMarkHandled: () -> Void

    @State private var didCopyCommand = false
    @State private var copyFeedbackTask: Task<Void, Never>?

    private static let detailDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        let request = task.request
        let riskStyle = IslandPalette.riskStyle(for: request.riskLevel)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("返回列表")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(IslandPalette.skyAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                }
                .buttonStyle(IslandPillButtonStyle())

                Text(task.reason.shortBadge)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(IslandPalette.amber)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(IslandPalette.amber.opacity(0.14)))
                    .overlay(Capsule().strokeBorder(IslandPalette.amber.opacity(0.40), lineWidth: 0.65))

                Text(request.riskLevel.localizedBadge)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(riskStyle.foreground)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(riskStyle.background))
                    .overlay(Capsule().strokeBorder(riskStyle.border, lineWidth: 0.65))

                Spacer(minLength: 4)

                Text(Self.detailDateFormatter.string(from: task.retainedAt))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(IslandPalette.textTertiary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    CompanyLogoBadgeView(
                        size: 26,
                        company: request.company,
                        amberAlert: !task.policyPreApproved
                    )

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("\(request.agentName) · \(request.toolName)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(IslandPalette.textPrimary)
                            .lineLimit(1)

                        HStack(spacing: 5) {
                            Text(task.reason.localizedLabel)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(IslandPalette.cyanMuted)
                                .lineLimit(1)

                            if task.policyPreApproved {
                                Text("已预设同类放行")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(IslandPalette.emerald)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(IslandPalette.emerald.opacity(0.14)))
                                    .overlay(Capsule().strokeBorder(IslandPalette.emerald.opacity(0.40), lineWidth: 0.6))
                            }
                        }
                    }
                }

                ScrollView([.horizontal, .vertical]) {
                    Text("$ \(request.commandPreview)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(red: 0.945, green: 0.953, blue: 0.976))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)

                if let dir = request.workingDirectory, !dir.isEmpty {
                    Text("目录: \(dir)")
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundStyle(IslandPalette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                OceanCardSurface(cornerRadius: 12, isHovered: true, showBottomGlow: true)
            )

            HStack(spacing: 6) {
                Button {
                    copyCommand(request.commandPreview)
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: didCopyCommand ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(didCopyCommand ? "已复制" : "复制命令")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(didCopyCommand ? IslandPalette.emerald : IslandPalette.skyAccent)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                }
                .buttonStyle(
                    IslandPillButtonStyle(
                        isHighlighted: didCopyCommand,
                        borderColor: didCopyCommand
                            ? IslandPalette.emerald.opacity(0.55)
                            : IslandPalette.cobaltPillBorder.opacity(0.55)
                    )
                )

                Button(action: onPreApproveSimilar) {
                    HStack(spacing: 3.5) {
                        if task.policyPreApproved {
                            Image(systemName: "checkmark.shield")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        Text(task.policyPreApproved ? "已同类放行" : "同类放行")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(task.policyPreApproved ? IslandPalette.emerald : IslandPalette.skyAccent)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                }
                .buttonStyle(
                    IslandPillButtonStyle(
                        isHighlighted: task.policyPreApproved,
                        borderColor: task.policyPreApproved
                            ? IslandPalette.emerald.opacity(0.55)
                            : IslandPalette.cobaltPillBorder.opacity(0.55)
                    )
                )
                .disabled(task.policyPreApproved)

                Spacer(minLength: 4)

                Button(action: onFocusTerminal) {
                    HStack(spacing: 3.5) {
                        Image(systemName: "terminal")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("聚焦终端")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(IslandPalette.textPrimary)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                }
                .buttonStyle(IslandPrimaryGlowButtonStyle(cornerRadius: 10))

                Button(action: onMarkHandled) {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                        Text("已处理")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(IslandPalette.textSecondary)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                }
                .buttonStyle(IslandPillButtonStyle(borderColor: IslandPalette.cardBorder.opacity(0.55)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onDisappear {
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
        }
        .onChange(of: task.id) { _, _ in
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
            didCopyCommand = false
        }
    }

    private func copyCommand(_ command: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
        didCopyCommand = true
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            didCopyCommand = false
        }
    }
}

private struct UnhandledNoticeRowTile: View {
    let notice: ExtensionNotice
    let onSelect: () -> Void
    let onDismiss: () -> Void
    @State private var isHovered = false

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        let badgeStyle = IslandPalette.noticeBadgeStyle(for: notice.style, priority: notice.priority)

        HStack(spacing: 8) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    CompanyLogoBadgeView(
                        size: 26,
                        company: notice.company,
                        amberAlert: notice.style == .warning || (notice.style == .info && notice.priority == .urgent)
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(notice.badgeText ?? notice.source)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(badgeStyle.foreground)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(badgeStyle.background))
                                .overlay(Capsule().strokeBorder(badgeStyle.border, lineWidth: 0.6))

                            Text(notice.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(IslandPalette.textPrimary)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            Text(Self.timeFormatter.string(from: notice.createdAt))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(IslandPalette.textTertiary)
                        }

                        Text(notice.body)
                            .font(.system(size: 10.5))
                            .foregroundStyle(IslandPalette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(IslandPalette.skyAccent.opacity(isHovered ? 0.95 : 0.55))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(IslandPalette.textSecondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(IslandPalette.cobaltPillLeft.opacity(0.85)))
                    .overlay(Circle().strokeBorder(IslandPalette.cobaltPillBorder.opacity(0.45), lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .help("标记为已处理")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            OceanCardSurface(
                cornerRadius: 13,
                isHovered: isHovered,
                showBottomGlow: isHovered,
                accentBorder: rowBorderColor
            )
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var rowBorderColor: Color {
        switch notice.style {
        case .error:
            return IslandPalette.softRed.opacity(isHovered ? 0.60 : 0.38)
        case .warning:
            return IslandPalette.amber.opacity(isHovered ? 0.58 : 0.34)
        case .completion, .info:
            return IslandPalette.cardBorder.opacity(isHovered ? 0.78 : 0.48)
        }
    }
}

private struct UnhandledNoticeDetailView: View {
    let notice: ExtensionNotice
    let onBack: () -> Void
    let onAction: () -> Void
    let onMarkHandled: () -> Void

    private static let detailDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        let badgeStyle = IslandPalette.noticeBadgeStyle(for: notice.style, priority: notice.priority)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("返回列表")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(IslandPalette.skyAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                }
                .buttonStyle(IslandPillButtonStyle())

                Text(notice.badgeText ?? notice.source)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(badgeStyle.foreground)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(badgeStyle.background))
                    .overlay(Capsule().strokeBorder(badgeStyle.border, lineWidth: 0.65))

                Spacer()

                Text(Self.detailDateFormatter.string(from: notice.createdAt))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(IslandPalette.textTertiary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    CompanyLogoBadgeView(
                        size: 26,
                        company: notice.company,
                        amberAlert: notice.style == .warning || (notice.style == .info && notice.priority == .urgent)
                    )

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(notice.title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(IslandPalette.textPrimary)
                            .lineLimit(2)

                        Text("来源：\(notice.source)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(IslandPalette.cyanMuted)
                    }
                }

                ScrollView {
                    Text(notice.body)
                        .font(.system(size: 11.5))
                        .foregroundStyle(IslandPalette.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                OceanCardSurface(cornerRadius: 12, isHovered: true, showBottomGlow: true)
            )

            HStack(spacing: 8) {
                Spacer()

                if let actionLabel = notice.actionLabel, !actionLabel.isEmpty {
                    Button(action: onAction) {
                        Text(actionLabel)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(IslandPalette.textPrimary)
                            .padding(.horizontal, 13)
                            .frame(height: 28)
                    }
                    .buttonStyle(IslandPrimaryGlowButtonStyle(cornerRadius: 10))
                }

                Button(action: onMarkHandled) {
                    Text("标记已处理")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(IslandPalette.skyAccent)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                }
                .buttonStyle(IslandPillButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
