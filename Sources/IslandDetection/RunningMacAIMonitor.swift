import AppKit
import Foundation
import IslandCore

@MainActor
public final class RunningMacAIMonitor {
    public var onDesktopAgentsChanged: (([AgentInstance]) -> Void)?
    public var onCLIAgentsChanged: (([AgentInstance]) -> Void)?

    public let cliScanInterval: TimeInterval
    public private(set) var isRunning = false
    public private(set) var isScreenAsleep = false

    private let detector: RunningAIDetector
    private let notificationCenter: NotificationCenter
    private nonisolated(unsafe) var observerTokens: [NSObjectProtocol] = []
    private var cliScanLoopTask: Task<Void, Never>?
    private var cliScanGeneration: UInt64 = 0
    private var lastDesktopSignature: [AgentSignature]?
    private var lastCLISignature: [AgentSignature]?

    public init(
        detector: RunningAIDetector = RunningAIDetector(),
        cliScanInterval: TimeInterval = 3.0,
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.detector = detector
        self.cliScanInterval = max(0.5, cliScanInterval)
        self.notificationCenter = notificationCenter
    }

    deinit {
        cliScanLoopTask?.cancel()
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
    }

    public func start() {
        guard !isRunning else {
            return
        }

        isRunning = true
        registerWorkspaceObservers()
        refreshNow()

        if !isScreenAsleep {
            startCLIScanLoop()
        }
    }

    public func stop() {
        guard isRunning else {
            return
        }

        isRunning = false
        cliScanGeneration &+= 1
        stopCLIScanLoop()
        unregisterWorkspaceObservers()
    }

    public func refreshNow() {
        refreshDesktopAgents(forceEmit: true)
        refreshCLIAgentsSynchronously(forceEmit: true)
    }

    private func registerWorkspaceObservers() {
        guard observerTokens.isEmpty else {
            return
        }

        let launchToken = notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDesktopAgents(forceEmit: false)
            }
        }

        let terminateToken = notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDesktopAgents(forceEmit: false)
            }
        }

        let sleepToken = notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenSleep()
            }
        }

        let wakeToken = notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenWake()
            }
        }

        observerTokens = [launchToken, terminateToken, sleepToken, wakeToken]
    }

    private func unregisterWorkspaceObservers() {
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
        observerTokens.removeAll()
    }

    private func handleScreenSleep() {
        isScreenAsleep = true
        cliScanGeneration &+= 1
        stopCLIScanLoop()
    }

    private func handleScreenWake() {
        isScreenAsleep = false
        guard isRunning else {
            return
        }

        refreshNow()
        startCLIScanLoop()
    }

    private func startCLIScanLoop() {
        stopCLIScanLoop()
        let interval = cliScanInterval
        let generation = cliScanGeneration

        cliScanLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else {
                    break
                }
                guard self.isRunning, !self.isScreenAsleep, self.cliScanGeneration == generation else {
                    break
                }
                await self.refreshCLIAgentsInBackground(generation: generation)
            }
        }
    }

    private func stopCLIScanLoop() {
        cliScanLoopTask?.cancel()
        cliScanLoopTask = nil
    }

    private func refreshDesktopAgents(forceEmit: Bool) {
        let agents = detector.detectRunningDesktopAgents()
        emitDesktopAgentsIfNeeded(agents, forceEmit: forceEmit)
    }

    private func refreshCLIAgentsSynchronously(forceEmit: Bool) {
        let agents = detector.detectRunningCLIAgents()
        emitCLIAgentsIfNeeded(agents, forceEmit: forceEmit)
    }

    private func refreshCLIAgentsInBackground(generation: UInt64) async {
        let detector = self.detector
        let agents = await Task.detached(priority: .utility) {
            detector.detectRunningCLIAgents()
        }.value

        guard isRunning, !isScreenAsleep, cliScanGeneration == generation else {
            return
        }

        emitCLIAgentsIfNeeded(agents, forceEmit: false)
    }

    private func emitDesktopAgentsIfNeeded(_ agents: [AgentInstance], forceEmit: Bool) {
        let signature = agents.map(AgentSignature.init)
        if !forceEmit, signature == lastDesktopSignature {
            return
        }
        lastDesktopSignature = signature
        onDesktopAgentsChanged?(agents)
    }

    private func emitCLIAgentsIfNeeded(_ agents: [AgentInstance], forceEmit: Bool) {
        let signature = agents.map(AgentSignature.init)
        if !forceEmit, signature == lastCLISignature {
            return
        }
        lastCLISignature = signature
        onCLIAgentsChanged?(agents)
    }
}

private struct AgentSignature: Equatable {
    let id: String
    let name: String
    let company: AICompany
    let source: AgentSourceKind
    let status: AgentRunStatus
    let subtitle: String
    let workspacePath: String?
    let processIdentifier: Int32?
    let bundleIdentifier: String?
    let terminalInfo: TerminalSessionInfo?
    let isDeepIntegrated: Bool
    let quickActionLabel: String

    init(_ agent: AgentInstance) {
        self.id = agent.id
        self.name = agent.name
        self.company = agent.company
        self.source = agent.source
        self.status = agent.status
        self.subtitle = agent.subtitle
        self.workspacePath = agent.workspacePath
        self.processIdentifier = agent.processIdentifier
        self.bundleIdentifier = agent.bundleIdentifier
        self.terminalInfo = agent.terminalInfo
        self.isDeepIntegrated = agent.isDeepIntegrated
        self.quickActionLabel = agent.quickActionLabel
    }
}
