import AppKit
import Darwin
import Foundation
import IslandCore
import IslandDetection
import IslandIPC
import IslandUI

@MainActor
public final class AppCoordinator: NSObject {
    public let store: IslandStore
    private let socketServer: IslandSocketServer
    private let monitor: RunningMacAIMonitor
    private let focusActivator: WindowFocusActivator
    private let hookConfigManager: AgyHookConfigManager
    private let panelController: NotchPanelController
    private let presenceMonitor: UserPresenceMonitor
    private let persistence: PendingTasksPersistence
    private let scheduledReminderScheduler: ScheduledReminderScheduler
    private let ternEventMonitor: TernEventMonitor

    private var statusItem: NSStatusItem?
    private var demoAgentsLoaded = false
    private var demoAgentIDs: [String] = []
    private var demoWorkingTask: Task<Void, Never>?
    private var demoAwayReturnTask: Task<Void, Never>?
    private var stallWatchdogTask: Task<Void, Never>?
    private var workingWatchdogTask: Task<Void, Never>?
    private var sessionRuntimeInfoByAgentID: [String: AgentSessionRuntimeInfo] = [:]
    private var workingSinceByAgentID: [String: Date] = [:]
    private var inFlightMetadataFetchConversationIDs: Set<String> = []
    private var lastMetadataRefreshAtByConvID: [String: Date] = [:]
    private var completionSoundEnabled: Bool = true
    private var configuredApprovalTimeoutSeconds: Int = 300
    private var configuredApprovalMode: ApprovalManagementMode = .notifyOnly
    private var activeSounds: [ObjectIdentifier: NSSound] = [:]
    private let launchInDemoMode: Bool

    public init(
        socketPath: String = IslandPaths.defaultSocketPath,
        launchInDemoMode: Bool = false,
        persistence: PendingTasksPersistence? = PendingTasksPersistence()
    ) {
        let resolvedPersistence = persistence ?? PendingTasksPersistence()
        self.persistence = resolvedPersistence
        self.store = IslandStore(persistence: resolvedPersistence)
        self.monitor = RunningMacAIMonitor()
        self.presenceMonitor = UserPresenceMonitor()
        self.focusActivator = WindowFocusActivator()
        self.hookConfigManager = AgyHookConfigManager()
        self.scheduledReminderScheduler = ScheduledReminderScheduler()
        self.ternEventMonitor = TernEventMonitor()
        self.launchInDemoMode = launchInDemoMode

        let storeRef = self.store
        var coordinatorBox: (@MainActor (ToolActivityEvent) -> Void)?
        var agentUpsertBox: (@MainActor (AgentInstance) -> Void)?
        var agentRemoveBox: (@MainActor (String) -> Void)?
        var runtimeInfoBox: (@MainActor (AgentSessionRuntimeInfo) -> Void)?
        let handlers = IslandSocketServer.Handlers(
            onAgentUpsert: { agent in
                await MainActor.run {
                    if let handler = agentUpsertBox {
                        handler(agent)
                    } else {
                        storeRef.upsertAgent(agent)
                    }
                }
            },
            onAgentRemove: { agentID in
                await MainActor.run {
                    if let handler = agentRemoveBox {
                        handler(agentID)
                    } else {
                        storeRef.removeAgent(id: agentID)
                    }
                }
            },
            onApprovalRequest: { request in
                await MainActor.run {
                    storeRef.enqueueApproval(request)
                }
            },
            onApprovalDisconnected: { requestIDs in
                await MainActor.run {
                    _ = storeRef.handleApprovalDisconnected(ids: requestIDs)
                }
            },
            onExtensionNotice: { notice in
                await MainActor.run {
                    storeRef.pushExtensionNotice(notice)
                }
            },
            onToolActivity: { event in
                await MainActor.run {
                    if let handler = coordinatorBox {
                        handler(event)
                    } else {
                        storeRef.handleToolActivity(event)
                    }
                }
            },
            onSessionRuntimeInfo: { info in
                await MainActor.run {
                    if let handler = runtimeInfoBox {
                        handler(info)
                    }
                }
            },
            onClientActivity: { active in
                await MainActor.run {
                    if active {
                        storeRef.isAgySocketConnected = true
                    }
                }
            }
        )

        let server = IslandSocketServer(socketPath: socketPath, handlers: handlers)
        self.socketServer = server

        let activator = self.focusActivator
        let callbacks = IslandActionCallbacks(
            onFocusAgent: { agent in
                _ = activator.focus(agent: storeRef.resolvedAgentForFocus(agent))
            },
            onFocusApproval: { request in
                let targetAgent = storeRef.allAgents[request.agentID] ?? AgentInstance(
                    id: request.agentID,
                    name: request.agentName,
                    company: request.company,
                    source: .agyCLI,
                    status: .active,
                    subtitle: request.commandPreview,
                    workspacePath: request.workingDirectory,
                    isDeepIntegrated: true,
                    quickActionLabel: "聚焦终端"
                )
                _ = activator.focus(agent: storeRef.resolvedAgentForFocus(targetAgent))
            },
            onExtensionAction: { notice in
                storeRef.dismissExtensionNotice(id: notice.id)
                guard let payload = notice.actionPayload, !payload.isEmpty else {
                    return
                }
                let focusPrefix = "focus-agent:"
                if payload.hasPrefix(focusPrefix) {
                    let agentID = String(payload.dropFirst(focusPrefix.count))
                    let targetAgent = storeRef.allAgents[agentID] ?? AgentInstance(
                        id: agentID.isEmpty ? "agy:fallback" : agentID,
                        name: notice.source,
                        company: notice.company,
                        source: .agyCLI,
                        status: .completed,
                        subtitle: notice.body,
                        isDeepIntegrated: true,
                        quickActionLabel: notice.actionLabel ?? "聚焦终端"
                    )
                    _ = activator.focus(agent: storeRef.resolvedAgentForFocus(targetAgent))
                    return
                }
                if let url = URL(string: payload), url.scheme != nil {
                    NSWorkspace.shared.open(url)
                }
            },
            onDismissNotice: { id in
                storeRef.dismissExtensionNotice(id: id)
            }
        )

        self.panelController = NotchPanelController(
            store: storeRef,
            callbacks: callbacks,
            displayMode: .automatic
        )

        super.init()

        coordinatorBox = { [weak self] event in
            self?.handleIncomingToolActivity(event)
        }
        agentUpsertBox = { [weak self] agent in
            self?.handleIncomingAgentUpsert(agent)
        }
        agentRemoveBox = { [weak self] agentID in
            self?.handleIncomingAgentRemove(agentID)
        }
        runtimeInfoBox = { [weak self] info in
            self?.handleIncomingSessionRuntimeInfo(info)
        }

        self.store.onApprovalDecision = { response in
            _ = await server.sendApprovalResponse(response)
        }
        self.store.onExtensionAlertPresented = { [weak self] notice in
            self?.playNotificationSound(for: notice)
        }
        self.store.onApprovalsResumed = { [weak self] outcome in
            guard outcome != .none else { return }
            self?.playSystemSound(named: "Ping", volume: 0.42)
        }
        self.scheduledReminderScheduler.onNoticeGenerated = { [weak self] notice in
            self?.store.pushExtensionNotice(notice)
        }
    }

    public func start() {
        store.isAgyHookInstalled = hookConfigManager.isInstalled()
        configuredApprovalTimeoutSeconds = hookConfigManager.currentApprovalTimeoutSeconds() ?? 300
        configuredApprovalMode = hookConfigManager.currentApprovalMode() ?? .notifyOnly

        if let snapshot = persistence.load() {
            store.restorePersistedSnapshot(snapshot)
        }

        do {
            try socketServer.start()
            store.isAgySocketConnected = true
        } catch {
            store.isAgySocketConnected = false
            fputs("AIDynamicIsland: failed to start Unix socket server: \(error)\n", stderr)
        }

        presenceMonitor.onUserAway = { [weak self] in
            self?.store.markUserAway()
        }
        presenceMonitor.onUserReturned = { [weak self] in
            _ = self?.store.handleUserReturned()
        }
        presenceMonitor.start()

        monitor.onDesktopAgentsChanged = { [weak self] desktopAgents in
            self?.store.replaceDetectedAgents(fromSource: .macApp, agents: desktopAgents)
        }
        monitor.onCLIAgentsChanged = { [weak self] cliAgents in
            self?.reconcileDetectedCLIAgents(cliAgents)
        }
        monitor.start()
        ternEventMonitor.onEvent = { [weak self] event in
            self?.handleTernEvent(event)
        }
        ternEventMonitor.start()
        scheduledReminderScheduler.start()

        setupMenuBarItem()
        panelController.show()

        if launchInDemoMode {
            loadDemoRunningAgents()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                self?.triggerDemoApproval()
            }
        }
    }

    public func stop() {
        demoWorkingTask?.cancel()
        demoWorkingTask = nil
        demoAwayReturnTask?.cancel()
        demoAwayReturnTask = nil
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
        workingWatchdogTask?.cancel()
        workingWatchdogTask = nil
        presenceMonitor.stop()
        ternEventMonitor.stop()
        monitor.stop()
        scheduledReminderScheduler.stop()
        socketServer.stop()
        panelController.hide()
        store.cancelPendingTransitions()
    }

    private func reconcileDetectedCLIAgents(_ detected: [AgentInstance]) {
        let genericCLIAgents = detected.filter { $0.source == .cliProcess }
        let genericCLIIDs = Set(genericCLIAgents.map(\.id))
        let demoIDs = Set(demoAgentIDs)
        let preservedDemoCLIAgents = store.allAgents.values.filter {
            $0.source == .cliProcess && demoIDs.contains($0.id) && !genericCLIIDs.contains($0.id)
        }
        let fallbackAgyAgents = detected.filter { $0.source == .agyCLI && !$0.isDeepIntegrated }
        let fallbackIDs = Set(fallbackAgyAgents.map(\.id))

        store.replaceDetectedAgents(
            fromSource: .cliProcess,
            agents: genericCLIAgents + preservedDemoCLIAgents
        )

        // Remove stale non-deep-integrated agy fallback entries while preserving live socket sessions.
        let staleFallbackIDs = store.allAgents.values
            .filter { $0.source == .agyCLI && !$0.isDeepIntegrated && !fallbackIDs.contains($0.id) }
            .map(\.id)
        for staleID in staleFallbackIDs {
            store.removeAgent(id: staleID)
        }

        // Keep live fallback agy entries in store.allAgents so IslandState.visibleRunningAgents
        // supersedes matching workspaces during active socket turns and seamlessly restores
        // idle terminals once a turn stops.
        for agent in fallbackAgyAgents {
            store.upsertAgent(agent)
        }

        store.enrichDeepAgentTerminalInfo(from: fallbackAgyAgents)

        store.pruneOrphanedDeepAgySessions(
            liveFallbackAgyAgents: fallbackAgyAgents,
            excludingIDs: demoIDs,
            isProcessAlive: { pid in
                Darwin.kill(pid, 0) == 0 || errno != ESRCH
            }
        )

        let liveAgentIDs = Set(store.allAgents.keys)
        let now = Date()
        workingSinceByAgentID = workingSinceByAgentID.filter { liveAgentIDs.contains($0.key) }
        sessionRuntimeInfoByAgentID = sessionRuntimeInfoByAgentID.filter { id, info in
            liveAgentIDs.contains(id) || now.timeIntervalSince(info.observedAt) < 5.0
        }
        let activeConvIDs = Set(
            sessionRuntimeInfoByAgentID.values.map {
                $0.conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        )
        lastMetadataRefreshAtByConvID = lastMetadataRefreshAtByConvID.filter { convID, refreshedAt in
            activeConvIDs.contains(convID)
                || inFlightMetadataFetchConversationIDs.contains(convID)
                || now.timeIntervalSince(refreshedAt) < 300.0
        }
        syncWorkingWatchdogTask()
    }

    // MARK: - Menu Bar Companion Controls

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let symbol = NSImage(
                systemSymbolName: "sparkles",
                accessibilityDescription: "AI 灵动岛"
            )
            symbol?.isTemplate = true
            button.image = symbol
            button.toolTip = "AI 灵动岛"
        }

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.statusItem = item
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let socketStatusText = store.isAgySocketConnected
            ? "agy Socket：已连接"
            : "agy Socket：未启动"
        let statusHeader = NSMenuItem(title: socketStatusText, action: nil, keyEquivalent: "")
        statusHeader.isEnabled = false
        menu.addItem(statusHeader)

        let runningCount = store.visibleRunningAgents.count
        let runningHeader = NSMenuItem(
            title: "当前运行中 AI / Agent：\(runningCount) 个",
            action: nil,
            keyEquivalent: ""
        )
        runningHeader.isEnabled = false
        menu.addItem(runningHeader)

        if store.pendingApprovalCount > 0 || store.retainedApprovalCount > 0 {
            let approvalStatusHeader = NSMenuItem(
                title: "待审批：\(store.pendingApprovalCount) · 离开保留：\(store.retainedApprovalCount)",
                action: nil,
                keyEquivalent: ""
            )
            approvalStatusHeader.isEnabled = false
            menu.addItem(approvalStatusHeader)

            let resumeItem = NSMenuItem(
                title: "立即处理待审批 / 离开保留",
                action: #selector(handleResumePendingApprovals),
                keyEquivalent: ""
            )
            resumeItem.target = self
            menu.addItem(resumeItem)
        }

        menu.addItem(.separator())

        let toggleItem = NSMenuItem(
            title: "展开 / 收起灵动岛",
            action: #selector(handleToggleIsland),
            keyEquivalent: "i"
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let refreshItem = NSMenuItem(
            title: "立即刷新运行中 AI",
            action: #selector(handleRefreshNow),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        // Demo controls for effortless testing & acceptance
        let demoApprovalItem = NSMenuItem(
            title: "演示：触发 agy 审批弹窗",
            action: #selector(handleTriggerDemoApproval),
            keyEquivalent: "d"
        )
        demoApprovalItem.target = self
        menu.addItem(demoApprovalItem)

        let demoFileApprovalItem = NSMenuItem(
            title: "演示：触发文件编辑与跨目录访问审批",
            action: #selector(handleTriggerDemoFileApprovals),
            keyEquivalent: ""
        )
        demoFileApprovalItem.target = self
        menu.addItem(demoFileApprovalItem)

        let demoStallItem = NSMenuItem(
            title: "演示：模拟未知终端权限兜底提醒",
            action: #selector(handleTriggerDemoStall),
            keyEquivalent: ""
        )
        demoStallItem.target = self
        menu.addItem(demoStallItem)

        let demoMultiApprovalItem = NSMenuItem(
            title: "演示：触发多条并发审批 (3 项)",
            action: #selector(handleTriggerDemoMultiApproval),
            keyEquivalent: ""
        )
        demoMultiApprovalItem.target = self
        menu.addItem(demoMultiApprovalItem)

        let demoAwayReturnItem = NSMenuItem(
            title: "演示：模拟离开超时与回来继续处理",
            action: #selector(handleTriggerDemoAwayReturn),
            keyEquivalent: ""
        )
        demoAwayReturnItem.target = self
        menu.addItem(demoAwayReturnItem)

        let demoCompletionItem = NSMenuItem(
            title: "演示：触发 Agent 完成提醒",
            action: #selector(handleTriggerDemoCompletion),
            keyEquivalent: "c"
        )
        demoCompletionItem.target = self
        menu.addItem(demoCompletionItem)

        let demoWorkingItem = NSMenuItem(
            title: "演示：模拟 working 音波 → 完成提醒",
            action: #selector(handleTriggerDemoWorkingLifecycle),
            keyEquivalent: "w"
        )
        demoWorkingItem.target = self
        menu.addItem(demoWorkingItem)

        let demoNoticeItem = NSMenuItem(
            title: "演示：推送 5 秒未处理提醒",
            action: #selector(handleTriggerDemoNotice),
            keyEquivalent: "n"
        )
        demoNoticeItem.target = self
        menu.addItem(demoNoticeItem)

        let demoAgentsTitle = demoAgentsLoaded ? "清除演示运行数据" : "演示：加载运行中 AI 示例"
        let demoAgentsItem = NSMenuItem(
            title: demoAgentsTitle,
            action: #selector(handleToggleDemoAgents),
            keyEquivalent: ""
        )
        demoAgentsItem.target = self
        menu.addItem(demoAgentsItem)

        menu.addItem(.separator())

        let reminderMenu = NSMenu()
        let scheduledJobs = scheduledReminderScheduler.jobs
        for (index, job) in scheduledJobs.enumerated() {
            let scheduleText = String(format: "%02d:%02d", job.hour, job.minute)
            let enabledText = job.enabled ? "已启用" : "已停用"
            let lastRunText: String
            if scheduledReminderScheduler.runningJobIDs.contains(job.id) {
                lastRunText = "执行中…"
            } else if let record = scheduledReminderScheduler.runRecords[job.id] {
                if record.lastRunDay.isEmpty {
                    lastRunText = "仅预览 (\(record.lastStatus))"
                } else {
                    lastRunText = "\(record.lastRunDay) · \(record.lastStatus)"
                }
            } else {
                lastRunText = "尚未执行"
            }
            let jobHeader = NSMenuItem(
                title: "\(job.name) · \(scheduleText) · \(enabledText) · \(lastRunText)",
                action: nil,
                keyEquivalent: ""
            )
            jobHeader.isEnabled = false
            reminderMenu.addItem(jobHeader)

            let runNowItem = NSMenuItem(
                title: "立即执行：\(job.name)",
                action: #selector(handleRunScheduledJobNow(_:)),
                keyEquivalent: ""
            )
            runNowItem.target = self
            runNowItem.representedObject = job.id
            runNowItem.isEnabled = !scheduledReminderScheduler.runningJobIDs.contains(job.id)
            reminderMenu.addItem(runNowItem)

            let previewItem = NSMenuItem(
                title: "立即执行并预览结果：\(job.name)",
                action: #selector(handlePreviewScheduledJobNow(_:)),
                keyEquivalent: ""
            )
            previewItem.target = self
            previewItem.representedObject = job.id
            previewItem.isEnabled = !scheduledReminderScheduler.runningJobIDs.contains(job.id)
            reminderMenu.addItem(previewItem)

            let enableItem = NSMenuItem(
                title: "启用定时：\(job.name)",
                action: #selector(handleToggleScheduledJobEnabled(_:)),
                keyEquivalent: ""
            )
            enableItem.target = self
            enableItem.representedObject = job.id
            enableItem.state = job.enabled ? .on : .off
            reminderMenu.addItem(enableItem)

            if index < scheduledJobs.count - 1 {
                reminderMenu.addItem(.separator())
            }
        }
        if !scheduledJobs.isEmpty {
            reminderMenu.addItem(.separator())
        }

        let demoCourtHitItem = NSMenuItem(
            title: "演示：模拟法院新公告提醒",
            action: #selector(handleTriggerDemoCourtNotice),
            keyEquivalent: ""
        )
        demoCourtHitItem.target = self
        reminderMenu.addItem(demoCourtHitItem)

        let demoCourtErrorItem = NSMenuItem(
            title: "演示：模拟定时任务报错提醒",
            action: #selector(handleTriggerDemoScheduledJobError),
            keyEquivalent: ""
        )
        demoCourtErrorItem.target = self
        reminderMenu.addItem(demoCourtErrorItem)

        reminderMenu.addItem(.separator())

        let openConfigItem = NSMenuItem(
            title: "打开定时任务配置文件",
            action: #selector(handleOpenScheduledRemindersConfig),
            keyEquivalent: ""
        )
        openConfigItem.target = self
        reminderMenu.addItem(openConfigItem)

        let reminderSubmenuItem = NSMenuItem(title: "定时提醒", action: nil, keyEquivalent: "")
        reminderSubmenuItem.submenu = reminderMenu
        menu.addItem(reminderSubmenuItem)

        menu.addItem(.separator())

        // Display mode submenu (notch + external screen support)
        let displayMenu = NSMenu()
        let modes: [(DisplaySelectionMode, String)] = [
            (.automatic, "自动适配（优先刘海屏）"),
            (.mainDisplay, "始终跟随主显示器"),
            (.externalPreferred, "优先外接显示器")
        ]
        for (mode, title) in modes {
            let modeItem = NSMenuItem(
                title: title,
                action: #selector(handleSelectDisplayMode(_:)),
                keyEquivalent: ""
            )
            modeItem.target = self
            modeItem.representedObject = mode.rawValue
            modeItem.state = panelController.displayMode == mode ? .on : .off
            displayMenu.addItem(modeItem)
        }
        let displaySubmenuItem = NSMenuItem(title: "屏幕适配模式", action: nil, keyEquivalent: "")
        displaySubmenuItem.submenu = displayMenu
        menu.addItem(displaySubmenuItem)

        let timeoutMenu = NSMenu()
        let timeoutOptions: [(Int, String)] = [
            (120, "2 分钟"),
            (300, "5 分钟"),
            (600, "10 分钟")
        ]
        if !timeoutOptions.contains(where: { $0.0 == configuredApprovalTimeoutSeconds }) {
            let currentItem = NSMenuItem(
                title: "当前配置：\(Self.formatApprovalTimeout(configuredApprovalTimeoutSeconds))",
                action: nil,
                keyEquivalent: ""
            )
            currentItem.isEnabled = false
            timeoutMenu.addItem(currentItem)
            timeoutMenu.addItem(.separator())
        }
        for (seconds, title) in timeoutOptions {
            let timeoutItem = NSMenuItem(
                title: title,
                action: #selector(handleSelectApprovalTimeout(_:)),
                keyEquivalent: ""
            )
            timeoutItem.target = self
            timeoutItem.tag = seconds
            timeoutItem.state = configuredApprovalTimeoutSeconds == seconds ? .on : .off
            timeoutMenu.addItem(timeoutItem)
        }
        let timeoutSubmenuItem = NSMenuItem(title: "审批等待时长", action: nil, keyEquivalent: "")
        timeoutSubmenuItem.submenu = timeoutMenu
        menu.addItem(timeoutSubmenuItem)

        let approvalModeMenu = NSMenu()
        for mode in ApprovalManagementMode.allCases {
            let modeItem = NSMenuItem(
                title: mode.localizedTitle,
                action: #selector(handleSelectApprovalMode(_:)),
                keyEquivalent: ""
            )
            modeItem.target = self
            modeItem.representedObject = mode.rawValue
            modeItem.state = configuredApprovalMode == mode ? .on : .off
            approvalModeMenu.addItem(modeItem)
        }
        let approvalModeSubmenuItem = NSMenuItem(
            title: "审批托管模式（\(configuredApprovalMode.shortTitle)）",
            action: nil,
            keyEquivalent: ""
        )
        approvalModeSubmenuItem.submenu = approvalModeMenu
        menu.addItem(approvalModeSubmenuItem)

        if store.savedApprovalRuleCount > 0 {
            let clearRulesItem = NSMenuItem(
                title: "清除同类放行规则（\(store.savedApprovalRuleCount) 条）",
                action: #selector(handleClearSavedApprovalRules),
                keyEquivalent: ""
            )
            clearRulesItem.target = self
            menu.addItem(clearRulesItem)
        }

        let soundToggleItem = NSMenuItem(
            title: "完成提醒提示音",
            action: #selector(handleToggleCompletionSound),
            keyEquivalent: ""
        )
        soundToggleItem.target = self
        soundToggleItem.state = completionSoundEnabled ? .on : .off
        menu.addItem(soundToggleItem)

        // agy CLI Hooks management
        store.isAgyHookInstalled = hookConfigManager.isInstalled()
        if store.isAgyHookInstalled && !hookConfigManager.hasUniversalPreToolUseMatcher() {
            let upgradeHookItem = NSMenuItem(
                title: "升级 agy CLI 钩子（支持全工具审批）",
                action: #selector(handleUpgradeAgyHooks),
                keyEquivalent: ""
            )
            upgradeHookItem.target = self
            menu.addItem(upgradeHookItem)
        }
        let hookTitle = store.isAgyHookInstalled
            ? "卸载 agy CLI 全局钩子"
            : "安装 agy CLI 全局钩子..."
        let hookItem = NSMenuItem(
            title: hookTitle,
            action: #selector(handleToggleAgyHooks),
            keyEquivalent: ""
        )
        hookItem.target = self
        menu.addItem(hookItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 AI 灵动岛",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func handleToggleIsland() {
        store.toggleExpanded()
    }

    @objc private func handleResumePendingApprovals() {
        _ = store.resumePendingApprovals()
    }

    @objc private func handleRefreshNow() {
        monitor.refreshNow()
    }

    @objc private func handleTriggerDemoApproval() {
        triggerDemoApproval()
    }

    @objc private func handleTriggerDemoFileApprovals() {
        triggerDemoFileApprovals()
    }

    @objc private func handleTriggerDemoStall() {
        triggerDemoStall()
    }

    @objc private func handleTriggerDemoMultiApproval() {
        triggerDemoMultiApproval()
    }

    @objc private func handleTriggerDemoAwayReturn() {
        triggerDemoAwayReturn()
    }

    @objc private func handleTriggerDemoCompletion() {
        triggerDemoCompletion()
    }

    @objc private func handleTriggerDemoWorkingLifecycle() {
        triggerDemoWorkingLifecycle()
    }

    @objc private func handleToggleCompletionSound() {
        completionSoundEnabled.toggle()
    }

    @objc private func handleTriggerDemoNotice() {
        let notice = ExtensionNotice(
            id: "demo-notice-\(UUID().uuidString.prefix(8))",
            source: "Build Watch",
            title: "swift test 全部通过",
            body: "所有单元测试已通过，无编译警告。若 5 秒内未操作，将自动进入未处理列表供点击查看详情。",
            badgeText: "提醒通知",
            company: .google,
            priority: .high,
            autoExpand: true,
            actionLabel: "查看详情",
            actionPayload: nil
        )
        store.pushExtensionNotice(notice)
    }

    @objc private func handleToggleDemoAgents() {
        if demoAgentsLoaded {
            clearDemoRunningAgents()
        } else {
            loadDemoRunningAgents()
        }
    }

    @objc private func handleRunScheduledJobNow(_ sender: NSMenuItem) {
        guard let jobID = sender.representedObject as? String else { return }
        Task { @MainActor [weak self] in
            _ = await self?.scheduledReminderScheduler.runJobNow(id: jobID, forceNotify: false)
        }
    }

    @objc private func handlePreviewScheduledJobNow(_ sender: NSMenuItem) {
        guard let jobID = sender.representedObject as? String else { return }
        Task { @MainActor [weak self] in
            _ = await self?.scheduledReminderScheduler.runJobNow(id: jobID, forceNotify: true)
        }
    }

    @objc private func handleToggleScheduledJobEnabled(_ sender: NSMenuItem) {
        guard let jobID = sender.representedObject as? String,
              let job = scheduledReminderScheduler.jobs.first(where: { $0.id == jobID }) else {
            return
        }
        scheduledReminderScheduler.setJobEnabled(id: jobID, enabled: !job.enabled)
    }

    @objc private func handleTriggerDemoCourtNotice() {
        let notice = ExtensionNotice(
            id: "demo-court-notice-\(UUID().uuidString.prefix(8))",
            source: "法院公告监控",
            title: "法院公告新动态 · 王紫薇",
            body: "发现新公告：2027-01-06 | 北京市朝阳区人民法院 | 开庭公告",
            badgeText: "每日提醒",
            company: .custom("提醒"),
            priority: .high,
            style: .info,
            autoExpand: true
        )
        store.pushExtensionNotice(notice)
    }

    @objc private func handleTriggerDemoScheduledJobError() {
        let notice = ExtensionNotice(
            id: "demo-court-error-\(UUID().uuidString.prefix(8))",
            source: "法院公告监控",
            title: "法院公告新动态 · 王紫薇 · 执行失败",
            body: "查询失败: <urlopen error timed out>",
            badgeText: "定时任务异常",
            company: .custom("提醒"),
            priority: .high,
            style: .error,
            autoExpand: true
        )
        store.pushExtensionNotice(notice)
    }

    @objc private func handleOpenScheduledRemindersConfig() {
        let configURL = URL(fileURLWithPath: IslandPaths.scheduledRemindersConfigPath)
        if FileManager.default.fileExists(atPath: configURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([configURL])
        } else {
            NSWorkspace.shared.open(configURL.deletingLastPathComponent())
        }
    }

    @objc private func handleSelectDisplayMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DisplaySelectionMode(rawValue: raw) else {
            return
        }
        panelController.setDisplayMode(mode)
    }

    @objc private func handleSelectApprovalTimeout(_ sender: NSMenuItem) {
        let seconds = sender.tag
        guard seconds > 0 else { return }
        configuredApprovalTimeoutSeconds = seconds

        if hookConfigManager.isInstalled() {
            do {
                _ = try hookConfigManager.install(
                    hookBridgePath: resolveHookBridgePath(),
                    approvalTimeoutSeconds: seconds,
                    approvalMode: configuredApprovalMode
                )
            } catch {
                showAlert(
                    title: "更新审批等待时长失败",
                    message: error.localizedDescription
                )
            }
        }
    }

    @objc private func handleSelectApprovalMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = ApprovalManagementMode(rawValue: raw) else {
            return
        }
        configuredApprovalMode = mode

        if hookConfigManager.isInstalled() {
            do {
                _ = try hookConfigManager.install(
                    hookBridgePath: resolveHookBridgePath(),
                    approvalTimeoutSeconds: configuredApprovalTimeoutSeconds,
                    approvalMode: mode
                )
            } catch {
                showAlert(
                    title: "切换审批托管模式失败",
                    message: error.localizedDescription
                )
            }
        }
    }

    @objc private func handleClearSavedApprovalRules() {
        store.clearSavedApprovalRules()
    }

    @objc private func handleUpgradeAgyHooks() {
        let bridgePath = resolveHookBridgePath()
        do {
            let backup = try hookConfigManager.install(
                hookBridgePath: bridgePath,
                approvalTimeoutSeconds: configuredApprovalTimeoutSeconds,
                approvalMode: configuredApprovalMode
            )
            store.isAgyHookInstalled = true
            let backupNote = backup.map { "\n已备份原配置：\($0.lastPathComponent)" } ?? ""
            showAlert(
                title: "升级完成",
                message: "已将 PreToolUse 升级为全工具匹配（\(configuredApprovalMode.shortTitle)）。请新开或重启 agy 会话生效。\(backupNote)"
            )
        } catch {
            showAlert(title: "升级失败", message: error.localizedDescription)
        }
    }

    @objc private func handleToggleAgyHooks() {
        if hookConfigManager.isInstalled() {
            do {
                try hookConfigManager.uninstall()
                store.isAgyHookInstalled = false
                showAlert(
                    title: "已卸载 agy CLI 钩子",
                    message: "已从 ~/.gemini/config/hooks.json 移除 ai-dynamic-island 配置，其他钩子保持不变。"
                )
            } catch {
                showAlert(title: "卸载失败", message: error.localizedDescription)
            }
            return
        }

        let bridgePath = resolveHookBridgePath()
        let timeoutLabel = Self.formatApprovalTimeout(configuredApprovalTimeoutSeconds)
        let alert = NSAlert()
        alert.messageText = "安装 agy CLI 深度审批钩子？"
        alert.informativeText = "将把 ai-dynamic-island 写入 \(hookConfigManager.configURL.path)，原文件会自动备份为 .bak。\n\n审批托管模式：\(configuredApprovalMode.localizedTitle)\n审批等待时长：\(timeoutLabel)（\(configuredApprovalTimeoutSeconds) 秒）\n桥接程序：\(bridgePath)"
        alert.addButton(withTitle: "确认安装")
        alert.addButton(withTitle: "取消")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            do {
                let backup = try hookConfigManager.install(
                    hookBridgePath: bridgePath,
                    approvalTimeoutSeconds: configuredApprovalTimeoutSeconds,
                    approvalMode: configuredApprovalMode
                )
                store.isAgyHookInstalled = true
                let backupNote = backup.map { "\n已备份原配置：\($0.lastPathComponent)" } ?? ""
                showAlert(
                    title: "安装完成",
                    message: "下次 agy CLI 运行工具审批时将自动唤醒灵动岛（模式：\(configuredApprovalMode.shortTitle)，等待时长：\(timeoutLabel)）。\(backupNote)"
                )
            } catch {
                showAlert(title: "安装失败", message: error.localizedDescription)
            }
        }
    }

    @objc private func handleQuit() {
        stop()
        NSApp.terminate(nil)
    }

    // MARK: - Demo Helpers

    public func triggerDemoApproval() {
        let request = ApprovalRequest(
            id: "demo-approval-\(UUID().uuidString.prefix(8))",
            agentID: "agy:demo-session",
            agentName: "agy CLI",
            company: .google,
            conversationID: "ai-dynamic-island",
            toolName: "run_command",
            commandPreview: "git push origin feat/island-ui",
            workingDirectory: FileManager.default.currentDirectoryPath,
            reason: "需要确认推送分支到远程仓库",
            timeoutSeconds: 115
        )
        _ = store.enqueueApproval(request)
    }

    public func triggerDemoFileApprovals() {
        let suffix = String(UUID().uuidString.prefix(6))
        let workspacePath = FileManager.default.currentDirectoryPath
        let fileEdit = ApprovalRequest(
            id: "demo-file-edit-\(suffix)",
            agentID: "agy:demo-session",
            agentName: "agy CLI",
            company: .google,
            conversationID: "ai-dynamic-island",
            toolName: "edit_file",
            commandPreview: "\(workspacePath)/Sources/IslandCore/Models.swift",
            workingDirectory: workspacePath,
            reason: "文件编辑权限审批",
            riskLevel: .fileWrite,
            timeoutSeconds: configuredApprovalTimeoutSeconds
        )
        let fileAccess = ApprovalRequest(
            id: "demo-file-access-\(suffix)",
            agentID: "agy:demo-session",
            agentName: "agy CLI",
            company: .google,
            conversationID: "ai-dynamic-island",
            toolName: "read_file",
            commandPreview: "\(NSHomeDirectory())/.gemini/config/hooks.json",
            workingDirectory: workspacePath,
            reason: "访问工作区外文件",
            riskLevel: .fileAccess,
            timeoutSeconds: configuredApprovalTimeoutSeconds
        )
        _ = store.enqueueApproval(fileEdit)
        _ = store.enqueueApproval(fileAccess)
    }

    public func triggerDemoStall() {
        let toolCallID = "demo-stall-\(UUID().uuidString.prefix(6))"
        let startedEvent = ToolActivityEvent(
            toolCallID: toolCallID,
            agentID: "agy:demo-session",
            agentName: "agy CLI",
            company: .google,
            conversationID: "ai-dynamic-island",
            toolName: "read_file",
            preview: "~/.gemini/config/hooks.json",
            workingDirectory: FileManager.default.currentDirectoryPath,
            phase: .started,
            isCommandTool: false,
            timestamp: Date()
        )
        handleIncomingToolActivity(startedEvent)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            _ = self.store.handleTranscriptStepStatus(
                agentID: startedEvent.agentID,
                isWaitingForUser: true,
                isTerminalStep: false,
                toolName: startedEvent.toolName,
                preview: startedEvent.preview
            )
            try? await Task.sleep(for: .milliseconds(6500))
            guard !Task.isCancelled else { return }
            var finished = startedEvent
            finished.phase = .finished
            finished.timestamp = Date()
            self.handleIncomingToolActivity(finished)
        }
    }

    private func handleIncomingAgentUpsert(_ agent: AgentInstance) {
        let now = Date()
        store.upsertAgent(agent, now: now)

        if agent.source == .agyCLI && agent.isDeepIntegrated {
            let currentFallbackAgyAgents = store.allAgents.values.filter {
                $0.source == .agyCLI && !$0.isDeepIntegrated
            }
            store.enrichDeepAgentTerminalInfo(from: currentFallbackAgyAgents)
        }

        if agent.status.isWorking {
            workingSinceByAgentID[agent.id] = now
        } else {
            workingSinceByAgentID.removeValue(forKey: agent.id)
        }
        syncWorkingWatchdogTask()
    }

    private func handleIncomingAgentRemove(_ agentID: String) {
        store.removeAgent(id: agentID)
        workingSinceByAgentID.removeValue(forKey: agentID)
        sessionRuntimeInfoByAgentID.removeValue(forKey: agentID)
        syncWorkingWatchdogTask()
    }

    private func handleIncomingSessionRuntimeInfo(_ info: AgentSessionRuntimeInfo) {
        if var existing = sessionRuntimeInfoByAgentID[info.agentID] {
            let trimmedConversationID = info.conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedConversationID.isEmpty {
                existing.conversationID = trimmedConversationID
            }
            if let path = info.transcriptPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !path.isEmpty {
                existing.transcriptPath = path
            }
            if let address = info.lsAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
               !address.isEmpty {
                existing.lsAddress = address
            }
            if let token = info.csrfToken?.trimmingCharacters(in: .whitespacesAndNewlines),
               !token.isEmpty {
                existing.csrfToken = token
            }
            if let pid = info.agentPID, pid > 1 {
                existing.agentPID = pid
            }
            if info.observedAt >= existing.observedAt {
                existing.observedAt = info.observedAt
            }
            sessionRuntimeInfoByAgentID[info.agentID] = existing
        } else {
            sessionRuntimeInfoByAgentID[info.agentID] = info
        }
        if let resolved = sessionRuntimeInfoByAgentID[info.agentID],
           let lsAddress = resolved.lsAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lsAddress.isEmpty {
            let conversationID = resolved.conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
            let now = Date()
            let needsRefresh: Bool = {
                guard !conversationID.isEmpty,
                      !inFlightMetadataFetchConversationIDs.contains(conversationID) else {
                    return false
                }
                if store.conversationTitleByID[conversationID] == nil {
                    return true
                }
                guard let lastRefresh = lastMetadataRefreshAtByConvID[conversationID] else {
                    return true
                }
                return now.timeIntervalSince(lastRefresh) >= 10.0
            }()
            if needsRefresh {
                inFlightMetadataFetchConversationIDs.insert(conversationID)
                lastMetadataRefreshAtByConvID[conversationID] = now
                let csrfToken = resolved.csrfToken
                Task { @MainActor [weak self] in
                    let snapshot = await Task.detached(priority: .utility) {
                        await WorkingSessionProbe.queryConversationSnapshot(
                            lsAddress: lsAddress,
                            csrfToken: csrfToken,
                            conversationID: conversationID
                        )
                    }.value
                    guard let self else { return }
                    self.inFlightMetadataFetchConversationIDs.remove(conversationID)
                    guard let snapshot else { return }
                    self.lastMetadataRefreshAtByConvID[conversationID] = Date()
                    let rootParent = snapshot.rootConversationID.flatMap { $0 == snapshot.conversationID ? nil : $0 }
                    let derivedParentID = snapshot.parentConversationID.flatMap { $0 == snapshot.conversationID ? nil : $0 } ?? rootParent
                    self.store.updateConversationMetadata(
                        conversationID: conversationID,
                        title: snapshot.title,
                        parentConversationID: derivedParentID
                    )
                }
            }
        }
        syncWorkingWatchdogTask()
    }

    private func activeWorkingDeepAgyAgents() -> [AgentInstance] {
        let excluded = Set(demoAgentIDs)
        return store.allAgents.values.filter {
            $0.source == .agyCLI
                && $0.isDeepIntegrated
                && $0.status.isWorking
                && !excluded.contains($0.id)
        }
    }

    private func syncWorkingWatchdogTask() {
        guard !activeWorkingDeepAgyAgents().isEmpty else {
            workingWatchdogTask?.cancel()
            workingWatchdogTask = nil
            return
        }
        guard workingWatchdogTask == nil else {
            return
        }
        workingWatchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self else { return }
                if self.activeWorkingDeepAgyAgents().isEmpty {
                    self.workingWatchdogTask = nil
                    return
                }
                await self.evaluateWorkingSessions()
                if self.activeWorkingDeepAgyAgents().isEmpty {
                    self.workingWatchdogTask = nil
                    return
                }
            }
        }
    }

    private func evaluateWorkingSessions() async {
        let candidates = activeWorkingDeepAgyAgents()
        for agent in candidates {
            guard !Task.isCancelled else { return }
            if let pid = agent.processIdentifier ?? sessionRuntimeInfoByAgentID[agent.id]?.agentPID,
               pid > 1,
               Darwin.kill(pid, 0) != 0,
               errno == ESRCH {
                store.removeAgent(id: agent.id)
                sessionRuntimeInfoByAgentID.removeValue(forKey: agent.id)
                workingSinceByAgentID.removeValue(forKey: agent.id)
                continue
            }

            guard let runtimeInfo = sessionRuntimeInfoByAgentID[agent.id] else {
                continue
            }
            let workingSince = workingSinceByAgentID[agent.id] ?? agent.lastUpdated
            let isSubagent = agent.isSubagent
            let probeResult = await Task.detached(priority: .utility) { () -> (outcome: WorkingSessionProbeOutcome, snapshot: ConversationSnapshot?, subagents: [AgentSubagentNode]?) in
                var fetchedSnapshot: ConversationSnapshot?
                if let lsAddress = runtimeInfo.lsAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !lsAddress.isEmpty {
                    fetchedSnapshot = await WorkingSessionProbe.queryConversationSnapshot(
                        lsAddress: lsAddress,
                        csrfToken: runtimeInfo.csrfToken,
                        conversationID: runtimeInfo.conversationID
                    )
                    if let snapshot = fetchedSnapshot {
                        switch snapshot.runState {
                        case .idle, .cancelling:
                            return (.interruptedOrIdle, snapshot, [])
                        case .running:
                            if isSubagent {
                                return (.stillWorking, snapshot, nil)
                            }
                            let subagents = await WorkingSessionProbe.listActiveSubagents(
                                lsAddress: lsAddress,
                                csrfToken: runtimeInfo.csrfToken,
                                parentConversationID: runtimeInfo.conversationID
                            )
                            return (.stillWorking, snapshot, subagents)
                        case .unknown:
                            break
                        }
                    }
                }

                if let path = runtimeInfo.transcriptPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !path.isEmpty {
                    let tailOutcome = WorkingSessionProbe.inspectTranscriptTail(
                        atPath: path,
                        workingSince: workingSince
                    )
                    return (tailOutcome, fetchedSnapshot, nil)
                }

                return (.inconclusive, fetchedSnapshot, nil)
            }.value

            guard !Task.isCancelled else { return }
            guard store.allAgents[agent.id] != nil else {
                continue
            }
            if let snapshot = probeResult.snapshot {
                lastMetadataRefreshAtByConvID[runtimeInfo.conversationID] = Date()
                let rootParent = snapshot.rootConversationID.flatMap { $0 == snapshot.conversationID ? nil : $0 }
                let derivedParentID = snapshot.parentConversationID.flatMap { $0 == snapshot.conversationID ? nil : $0 } ?? rootParent
                store.updateConversationMetadata(
                    conversationID: runtimeInfo.conversationID,
                    title: snapshot.title,
                    parentConversationID: derivedParentID
                )
            }
            guard let currentAgent = store.allAgents[agent.id],
                  currentAgent.status.isWorking else {
                continue
            }
            let currentWorkingSince = workingSinceByAgentID[agent.id] ?? currentAgent.lastUpdated
            guard currentWorkingSince == workingSince else {
                continue
            }
            if probeResult.outcome == .interruptedOrIdle {
                _ = store.markAgentInterrupted(id: agent.id)
                workingSinceByAgentID.removeValue(forKey: agent.id)
                if !currentAgent.isSubagent {
                    store.syncDiscoveredSubagents(
                        parentConversationID: runtimeInfo.conversationID,
                        subagents: []
                    )
                }
            } else if probeResult.outcome == .stillWorking,
                      !currentAgent.isSubagent,
                      let subagents = probeResult.subagents {
                store.syncDiscoveredSubagents(
                    parentConversationID: runtimeInfo.conversationID,
                    subagents: subagents
                )
            }
        }
    }

    private func handleTernEvent(_ event: TernEvent) {
        switch event {
        case .statusChanged(let paneID, let state, let outcome):
            _ = store.handleTerminalPaneState(
                paneID: paneID,
                multiplexer: "Tern",
                state: state.rawValue,
                outcome: outcome
            )
        case .paneClosed(let paneID):
            _ = store.handleTerminalPaneState(
                paneID: paneID,
                multiplexer: "Tern",
                state: "closed"
            )
        }
    }

    private func handleIncomingToolActivity(_ event: ToolActivityEvent) {
        store.handleToolActivity(event)
        syncStallWatchdogTask()
    }

    private func syncStallWatchdogTask() {
        guard !store.inFlightTools.isEmpty else {
            stallWatchdogTask?.cancel()
            stallWatchdogTask = nil
            return
        }
        guard stallWatchdogTask == nil else {
            return
        }
        stallWatchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                guard !self.store.inFlightTools.isEmpty else {
                    self.stallWatchdogTask = nil
                    return
                }
                await self.evaluateInFlightToolStalls()
                if self.store.inFlightTools.isEmpty {
                    self.stallWatchdogTask = nil
                    return
                }
            }
        }
    }

    private func evaluateInFlightToolStalls() async {
        var earliestByAgentID: [String: (path: String, since: Date)] = [:]
        for record in store.inFlightTools.values {
            guard let rawPath = sessionRuntimeInfoByAgentID[record.agentID]?.transcriptPath?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawPath.isEmpty else {
                continue
            }
            if let existing = earliestByAgentID[record.agentID] {
                if record.startedAt < existing.since {
                    earliestByAgentID[record.agentID] = (path: rawPath, since: record.startedAt)
                }
            } else {
                earliestByAgentID[record.agentID] = (path: rawPath, since: record.startedAt)
            }
        }

        if !earliestByAgentID.isEmpty {
            let targets = earliestByAgentID
            let statuses = await Task.detached(priority: .utility) { () -> [String: TranscriptStepStatus] in
                var results: [String: TranscriptStepStatus] = [:]
                for (agentID, target) in targets {
                    results[agentID] = WorkingSessionProbe.inspectLatestStepStatus(
                        atPath: target.path,
                        since: target.since
                    )
                }
                return results
            }.value

            guard !Task.isCancelled else { return }
            let now = Date()
            for (agentID, stepStatus) in statuses {
                guard let target = earliestByAgentID[agentID],
                      let currentEarliest = store.inFlightTools.values
                        .filter({ $0.agentID == agentID })
                        .map(\.startedAt)
                        .min(),
                      currentEarliest == target.since else {
                    continue
                }
                switch stepStatus {
                case .done, .error, .canceled:
                    _ = store.handleTranscriptStepStatus(
                        agentID: agentID,
                        isWaitingForUser: false,
                        isTerminalStep: true,
                        now: now
                    )
                case .waitingForUser(let toolName, let preview):
                    _ = store.handleTranscriptStepStatus(
                        agentID: agentID,
                        isWaitingForUser: true,
                        isTerminalStep: false,
                        toolName: toolName,
                        preview: preview,
                        now: now
                    )
                case .active:
                    _ = store.handleTranscriptStepStatus(
                        agentID: agentID,
                        isWaitingForUser: false,
                        isTerminalStep: false,
                        now: now
                    )
                case .unknown:
                    break
                }
            }
        }

        _ = store.detectStalledTools(now: Date())
    }

    public func triggerDemoMultiApproval() {
        let suffix = String(UUID().uuidString.prefix(6))
        let workspacePath = FileManager.default.currentDirectoryPath
        let timeout = configuredApprovalTimeoutSeconds

        let requests = [
            ApprovalRequest(
                id: "demo-multi-1-\(suffix)",
                agentID: "agy:demo-a",
                agentName: "agy CLI · A",
                company: .google,
                conversationID: "feat/approval-queue",
                toolName: "run_command",
                commandPreview: "git push origin feat/approval-queue",
                workingDirectory: workspacePath,
                reason: "并发审批 #1 · 点击同类放行将同步放行 #2",
                riskLevel: .externalPush,
                timeoutSeconds: timeout
            ),
            ApprovalRequest(
                id: "demo-multi-2-\(suffix)",
                agentID: "agy:demo-b",
                agentName: "agy CLI · B",
                company: .google,
                conversationID: "feat/away-retention",
                toolName: "run_command",
                commandPreview: "git push origin feat/away-retention",
                workingDirectory: workspacePath,
                reason: "并发审批 #2 · 与 #1 同属 git push 前缀",
                riskLevel: .externalPush,
                timeoutSeconds: timeout
            ),
            ApprovalRequest(
                id: "demo-multi-3-\(suffix)",
                agentID: "agy:demo-c",
                agentName: "agy CLI · C",
                company: .google,
                conversationID: "cleanup-cache",
                toolName: "run_command",
                commandPreview: "rm -rf ./dist/old-cache",
                workingDirectory: workspacePath,
                reason: "并发审批 #3 · 高风险操作需单独确认",
                riskLevel: .destructive,
                timeoutSeconds: timeout
            )
        ]

        for request in requests {
            _ = store.enqueueApproval(request)
        }
    }

    public func triggerDemoAwayReturn() {
        demoAwayReturnTask?.cancel()
        demoAwayReturnTask = nil

        let suffix = String(UUID().uuidString.prefix(6))
        let workspacePath = FileManager.default.currentDirectoryPath

        store.collapse()
        store.markUserAway()

        let timedOutRequest = ApprovalRequest(
            id: "demo-away-timeout-\(suffix)",
            agentID: "agy:demo-away-a",
            agentName: "agy CLI · A",
            company: .google,
            conversationID: "away-timeout-demo",
            toolName: "run_command",
            commandPreview: "gh pr create --title \"feat: away-retention-demo\"",
            workingDirectory: workspacePath,
            reason: "模拟离开期间等待超时，已保留待回来查看",
            riskLevel: .externalPush,
            timeoutSeconds: 60
        )
        _ = store.enqueueApproval(timedOutRequest)
        _ = store.retainApproval(id: timedOutRequest.id, reason: .timedOut)

        let liveRequest = ApprovalRequest(
            id: "demo-away-live-\(suffix)",
            agentID: "agy:demo-away-b",
            agentName: "agy CLI · B",
            company: .google,
            conversationID: "away-live-demo",
            toolName: "run_command",
            commandPreview: "docker push ghcr.io/lixuekaibit/ai-dynamic-island:preview",
            workingDirectory: workspacePath,
            reason: "模拟离开期间仍在等待的审批，回来后自动续接",
            riskLevel: .externalPush,
            timeoutSeconds: configuredApprovalTimeoutSeconds
        )
        _ = store.enqueueApproval(liveRequest)

        demoAwayReturnTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            _ = self.store.handleUserReturned()
            self.demoAwayReturnTask = nil
        }
    }

    public func triggerDemoCompletion() {
        let notice = ExtensionNotice(
            id: "demo-completion-\(UUID().uuidString.prefix(8))",
            source: "agy CLI",
            title: "agy CLI 已完成任务",
            body: "ai-dynamic-island · 已完成本轮代码修改与 54 项测试验证",
            badgeText: "任务完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            actionLabel: "聚焦终端",
            actionPayload: "focus-agent:agy:demo-session"
        )
        store.pushExtensionNotice(notice)
    }

    public func triggerDemoWorkingLifecycle() {
        demoWorkingTask?.cancel()
        demoWorkingTask = nil

        let sessionID = "agy:demo-session"
        let workspacePath = FileManager.default.currentDirectoryPath

        store.upsertAgent(
            AgentInstance(
                id: sessionID,
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .thinking,
                subtitle: "ai-dynamic-island · 正在思考并执行任务",
                workspacePath: workspacePath,
                isDeepIntegrated: true,
                quickActionLabel: "聚焦终端"
            )
        )
        store.collapse()

        demoWorkingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.store.upsertAgent(
                AgentInstance(
                    id: sessionID,
                    name: "agy CLI",
                    company: .google,
                    source: .agyCLI,
                    status: .completed,
                    subtitle: "ai-dynamic-island · 已完成本轮代码修改与测试验证",
                    workspacePath: workspacePath,
                    isDeepIntegrated: true,
                    quickActionLabel: "聚焦终端"
                )
            )
            self.demoWorkingTask = nil
        }
    }

    private func playNotificationSound(for notice: ExtensionNotice) {
        let soundName: String
        let volume: Float
        switch notice.style {
        case .completion:
            soundName = "Glass"
            volume = 0.45
        case .error:
            soundName = "Basso"
            volume = 0.45
        case .warning:
            soundName = "Ping"
            volume = 0.40
        case .info:
            soundName = "Pop"
            volume = 0.38
        }

        playSystemSound(named: soundName, volume: volume)
    }

    private func playSystemSound(named name: String, volume: Float) {
        guard completionSoundEnabled else { return }
        guard let template = NSSound(named: NSSound.Name(name)) else { return }
        let sound: NSSound
        if let copy = template.copy() as? NSSound {
            sound = copy
        } else {
            template.stop()
            sound = template
        }
        sound.volume = volume
        sound.delegate = self
        activeSounds[ObjectIdentifier(sound)] = sound
        if !sound.play() {
            activeSounds.removeValue(forKey: ObjectIdentifier(sound))
        }
    }

    private static func formatApprovalTimeout(_ seconds: Int) -> String {
        if seconds % 60 == 0 {
            return "\(seconds / 60) 分钟"
        }
        return "\(seconds) 秒"
    }

    public func loadDemoRunningAgents() {
        let demoAgents: [AgentInstance] = [
            AgentInstance(
                id: "agy:demo-session",
                name: "agy CLI",
                company: .google,
                source: .agyCLI,
                status: .running,
                subtitle: "ai-dynamic-island · 正在执行任务",
                workspacePath: FileManager.default.currentDirectoryPath,
                terminalInfo: TerminalSessionInfo(
                    terminalApp: "Tern",
                    terminalID: "tern-win-1",
                    multiplexer: "Tern",
                    multiplexerSession: "win-1",
                    tabName: "01:CORE",
                    paneID: "p1",
                    paneTitle: "agy 1",
                    tty: "ttys025",
                    isSplitPane: true
                ),
                isDeepIntegrated: true,
                quickActionLabel: "聚焦终端",
                conversationID: "demo-session",
                conversationTitle: "AI 灵动岛树形视图重构"
            ),
            AgentInstance(
                id: "demo:codex",
                name: "Codex CLI",
                company: .openai,
                source: .cliProcess,
                status: .active,
                subtitle: "video-cratch · 终端会话",
                terminalInfo: TerminalSessionInfo(
                    terminalApp: "Tern",
                    terminalID: "tern-win-1",
                    multiplexer: "Tern",
                    multiplexerSession: "win-1",
                    tabName: "01:CORE",
                    paneID: "p2",
                    paneTitle: "codex",
                    tty: "ttys000",
                    isSplitPane: true
                ),
                isDeepIntegrated: false,
                quickActionLabel: "聚焦终端"
            ),
            AgentInstance(
                id: "demo:chatgpt",
                name: "ChatGPT",
                company: .openai,
                source: .externalPlugin("demo"),
                status: .active,
                subtitle: "macOS 原生桌面应用",
                bundleIdentifier: "com.openai.chat",
                terminalInfo: nil,
                isDeepIntegrated: false,
                quickActionLabel: "切换窗口"
            ),
            AgentInstance(
                id: "demo:ollama",
                name: "Ollama",
                company: .ollama,
                source: .externalPlugin("demo"),
                status: .running,
                subtitle: "本地模型服务 · 推理中",
                terminalInfo: nil,
                isDeepIntegrated: false,
                quickActionLabel: "查看"
            )
        ]
        demoAgentIDs = demoAgents.map(\.id)
        for agent in demoAgents {
            store.upsertAgent(agent)
        }
        store.syncDiscoveredSubagents(
            parentConversationID: "demo-session",
            subagents: [
                AgentSubagentNode(
                    id: "agy:demo-subagent",
                    conversationID: "demo-subagent",
                    parentConversationID: "demo-session",
                    title: "运行检测与 IPC 适配",
                    status: .running
                )
            ]
        )
        demoAgentsLoaded = true
    }

    public func clearDemoRunningAgents() {
        demoWorkingTask?.cancel()
        demoWorkingTask = nil
        store.syncDiscoveredSubagents(parentConversationID: "demo-session", subagents: [])
        for id in demoAgentIDs {
            store.removeAgent(id: id)
            workingSinceByAgentID.removeValue(forKey: id)
            sessionRuntimeInfoByAgentID.removeValue(forKey: id)
        }
        demoAgentIDs = []
        demoAgentsLoaded = false
        syncWorkingWatchdogTask()
    }

    private func resolveHookBridgePath() -> String {
        let executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let sibling = executableURL.deletingLastPathComponent().appendingPathComponent("aidi-hook-bridge")
        if FileManager.default.isExecutableFile(atPath: sibling.path) {
            return sibling.path
        }
        if let bundleExec = Bundle.main.url(forAuxiliaryExecutable: "aidi-hook-bridge") {
            return bundleExec.path
        }
        return sibling.path
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        _ = alert.runModal()
    }
}

extension AppCoordinator: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu(menu)
    }
}

extension AppCoordinator: NSSoundDelegate {
    public func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
        activeSounds.removeValue(forKey: ObjectIdentifier(sound))
    }
}
