import AppKit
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

    private var statusItem: NSStatusItem?
    private var demoAgentsLoaded = false
    private var demoAgentIDs: [String] = []
    private let launchInDemoMode: Bool

    public init(
        socketPath: String = IslandPaths.defaultSocketPath,
        launchInDemoMode: Bool = false
    ) {
        self.store = IslandStore()
        self.monitor = RunningMacAIMonitor()
        self.focusActivator = WindowFocusActivator()
        self.hookConfigManager = AgyHookConfigManager()
        self.launchInDemoMode = launchInDemoMode

        let storeRef = self.store
        let handlers = IslandSocketServer.Handlers(
            onAgentUpsert: { agent in
                await MainActor.run {
                    storeRef.upsertAgent(agent)
                }
            },
            onAgentRemove: { agentID in
                await MainActor.run {
                    storeRef.removeAgent(id: agentID)
                }
            },
            onApprovalRequest: { request in
                await MainActor.run {
                    storeRef.enqueueApproval(request)
                }
            },
            onExtensionNotice: { notice in
                await MainActor.run {
                    storeRef.pushExtensionNotice(notice)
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
                _ = activator.focus(agent: agent)
            },
            onExtensionAction: { notice in
                storeRef.dismissExtensionNotice(id: notice.id)
                if let payload = notice.actionPayload,
                   let url = URL(string: payload),
                   url.scheme != nil {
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

        self.store.onApprovalDecision = { response in
            _ = await server.sendApprovalResponse(response)
        }
    }

    public func start() {
        store.isAgyHookInstalled = hookConfigManager.isInstalled()

        do {
            try socketServer.start()
            store.isAgySocketConnected = true
        } catch {
            store.isAgySocketConnected = false
            fputs("AIDynamicIsland: failed to start Unix socket server: \(error)\n", stderr)
        }

        monitor.onDesktopAgentsChanged = { [weak self] desktopAgents in
            self?.store.replaceDetectedAgents(fromSource: .macApp, agents: desktopAgents)
        }
        monitor.onCLIAgentsChanged = { [weak self] cliAgents in
            self?.reconcileDetectedCLIAgents(cliAgents)
        }
        monitor.start()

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
        monitor.stop()
        socketServer.stop()
        panelController.hide()
        store.cancelPendingTransitions()
    }

    private func reconcileDetectedCLIAgents(_ detected: [AgentInstance]) {
        let genericCLIAgents = detected.filter { $0.source == .cliProcess }
        let fallbackAgyAgents = detected.filter { $0.source == .agyCLI && !$0.isDeepIntegrated }
        let fallbackIDs = Set(fallbackAgyAgents.map(\.id))

        store.replaceDetectedAgents(fromSource: .cliProcess, agents: genericCLIAgents)

        // Remove stale non-deep-integrated agy fallback entries while preserving live socket sessions.
        let staleFallbackIDs = store.allAgents.values
            .filter { $0.source == .agyCLI && !$0.isDeepIntegrated && !fallbackIDs.contains($0.id) }
            .map(\.id)
        for staleID in staleFallbackIDs {
            store.removeAgent(id: staleID)
        }

        // Only skip a fallback agy process when a live deep-integrated socket session already covers that workspace.
        let activeDeepAgyWorkspaces: Set<String> = Set(
            store.allAgents.values.compactMap { agent in
                guard agent.source == .agyCLI,
                      agent.isDeepIntegrated,
                      agent.status.isLiveRunning,
                      let path = agent.workspacePath,
                      !path.isEmpty else {
                    return nil
                }
                return URL(fileURLWithPath: path).standardizedFileURL.path
            }
        )

        for agent in fallbackAgyAgents {
            if let path = agent.workspacePath,
               !path.isEmpty,
               activeDeepAgyWorkspaces.contains(URL(fileURLWithPath: path).standardizedFileURL.path) {
                store.removeAgent(id: agent.id)
                continue
            }
            store.upsertAgent(agent)
        }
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

        let demoNoticeItem = NSMenuItem(
            title: "演示：推送扩展提醒卡片",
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

        // agy CLI Hooks management
        store.isAgyHookInstalled = hookConfigManager.isInstalled()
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

    @objc private func handleRefreshNow() {
        monitor.refreshNow()
    }

    @objc private func handleTriggerDemoApproval() {
        triggerDemoApproval()
    }

    @objc private func handleTriggerDemoNotice() {
        let notice = ExtensionNotice(
            id: "demo-notice-\(UUID().uuidString.prefix(8))",
            source: "Build Watch",
            title: "swift test 全部通过",
            body: "44 项单元测试已通过，无编译警告。预留扩展提醒槽位可接入任意工具通知。",
            badgeText: "扩展提醒",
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

    @objc private func handleSelectDisplayMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DisplaySelectionMode(rawValue: raw) else {
            return
        }
        panelController.setDisplayMode(mode)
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
        let alert = NSAlert()
        alert.messageText = "安装 agy CLI 深度审批钩子？"
        alert.informativeText = "将把 ai-dynamic-island 写入 \(hookConfigManager.configURL.path)，原文件会自动备份为 .bak。\n\n桥接程序：\(bridgePath)"
        alert.addButton(withTitle: "确认安装")
        alert.addButton(withTitle: "取消")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            do {
                let backup = try hookConfigManager.install(hookBridgePath: bridgePath)
                store.isAgyHookInstalled = true
                let backupNote = backup.map { "\n已备份原配置：\($0.lastPathComponent)" } ?? ""
                showAlert(
                    title: "安装完成",
                    message: "下次 agy CLI 运行工具审批时将自动唤醒灵动岛。\(backupNote)"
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
                isDeepIntegrated: true,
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
                isDeepIntegrated: false,
                quickActionLabel: "查看"
            )
        ]
        demoAgentIDs = demoAgents.map(\.id)
        for agent in demoAgents {
            store.upsertAgent(agent)
        }
        demoAgentsLoaded = true
    }

    public func clearDemoRunningAgents() {
        for id in demoAgentIDs {
            store.removeAgent(id: id)
        }
        demoAgentIDs = []
        demoAgentsLoaded = false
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
