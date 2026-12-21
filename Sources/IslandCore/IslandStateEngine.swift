import Foundation
import Observation

public struct IslandState: Equatable, Sendable {
    public static let maxStoredNotices = 50

    public var allAgents: [String: AgentInstance]
    public var approvalQueue: [ApprovalRequest]
    public var extensionNotices: [ExtensionNotice]
    public var policyEngine: ApprovalPolicyEngine
    public var presentationMode: IslandPresentationMode
    public var isAgySocketConnected: Bool
    public var isAgyHookInstalled: Bool
    public var selectedTab: DockTab

    public init(
        allAgents: [String: AgentInstance] = [:],
        approvalQueue: [ApprovalRequest] = [],
        extensionNotices: [ExtensionNotice] = [],
        policyEngine: ApprovalPolicyEngine = ApprovalPolicyEngine(),
        presentationMode: IslandPresentationMode = .collapsed,
        isAgySocketConnected: Bool = false,
        isAgyHookInstalled: Bool = false,
        selectedTab: DockTab = .running
    ) {
        self.allAgents = allAgents
        self.approvalQueue = approvalQueue
        self.extensionNotices = extensionNotices
        self.policyEngine = policyEngine
        self.presentationMode = presentationMode
        self.isAgySocketConnected = isAgySocketConnected
        self.isAgyHookInstalled = isAgyHookInstalled
        self.selectedTab = selectedTab
    }

    public var visibleRunningAgents: [AgentInstance] {
        let liveAgents = allAgents.values.filter { $0.status.isLiveRunning }

        // Count active deep-integrated agy socket sessions per standardized workspace path
        // so matching process-scanned fallback agy rows are superseded in real time without
        // losing idle terminals after Stop or extra terminals in the same directory.
        var deepAgyCountsByWorkspace: [String: Int] = [:]
        for agent in liveAgents where agent.source == .agyCLI && agent.isDeepIntegrated {
            if let key = Self.normalizedWorkspacePath(agent.workspacePath) {
                deepAgyCountsByWorkspace[key, default: 0] += 1
            }
        }

        let sortedLive = liveAgents.sorted { lhs, rhs in
            if lhs.isDeepIntegrated != rhs.isDeepIntegrated {
                return lhs.isDeepIntegrated
            }
            if lhs.company.sortPriority != rhs.company.sortPriority {
                return lhs.company.sortPriority < rhs.company.sortPriority
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        var result: [AgentInstance] = []
        result.reserveCapacity(sortedLive.count)
        for agent in sortedLive {
            if agent.source == .agyCLI && !agent.isDeepIntegrated,
               let key = Self.normalizedWorkspacePath(agent.workspacePath),
               let remaining = deepAgyCountsByWorkspace[key],
               remaining > 0 {
                deepAgyCountsByWorkspace[key] = remaining - 1
                continue
            }
            result.append(agent)
        }
        return result
    }

    private static func normalizedWorkspacePath(_ rawPath: String?) -> String? {
        guard let trimmed = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: trimmed)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }

    public var collapsedRunningCompanies: [AICompany] {
        var seen = Set<AICompany>()
        var companies: [AICompany] = []
        for agent in visibleRunningAgents {
            if seen.insert(agent.company).inserted {
                companies.append(agent.company)
            }
        }
        return companies.sorted { lhs, rhs in
            if lhs.sortPriority != rhs.sortPriority {
                return lhs.sortPriority < rhs.sortPriority
            }
            return lhs.key < rhs.key
        }
    }

    public var hasWorkingAgent: Bool {
        visibleRunningAgents.contains { $0.status.isWorking }
    }

    public var pendingApprovalCount: Int {
        approvalQueue.count
    }

    public var unhandledNotices: [ExtensionNotice] {
        extensionNotices
    }

    public var unhandledNoticeCount: Int {
        extensionNotices.count
    }

    public var totalUnhandledCount: Int {
        approvalQueue.count + extensionNotices.count
    }

    public var isApprovalPresentationActive: Bool {
        switch presentationMode {
        case .alertPeek, .approval, .confirmation:
            return true
        case .collapsed, .expanded, .extensionAlert:
            return false
        }
    }

    public mutating func upsertAgent(
        _ agent: AgentInstance,
        now: Date = Date(),
        emitCompletionAlert: Bool = true
    ) {
        let previous = allAgents[agent.id]
        allAgents[agent.id] = agent

        guard emitCompletionAlert,
              let previous,
              previous.status.isWorking || previous.status == .waitingApproval,
              agent.status == .completed || agent.status == .error else {
            return
        }

        let isError = (agent.status == .error)
        let trimmedSubtitle = agent.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: String
        if !trimmedSubtitle.isEmpty {
            body = trimmedSubtitle
        } else if let workspacePath = agent.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !workspacePath.isEmpty {
            let folder = URL(fileURLWithPath: workspacePath).lastPathComponent
            let suffix = isError ? "执行异常" : "已完成本轮任务"
            body = (folder.isEmpty || folder == "/") ? suffix : "\(folder) \(suffix)"
        } else {
            body = isError ? "执行异常" : "已完成本轮任务"
        }

        let notice = ExtensionNotice(
            id: "completion:\(agent.id)",
            source: agent.name,
            title: isError ? "\(agent.name) 执行异常" : "\(agent.name) 已完成任务",
            body: body,
            badgeText: isError ? "执行异常" : "任务完成",
            company: agent.company,
            priority: isError ? .urgent : .high,
            style: isError ? .error : .completion,
            autoExpand: true,
            createdAt: now,
            actionLabel: agent.quickActionLabel,
            actionPayload: "focus-agent:\(agent.id)"
        )
        pushExtensionNotice(notice)
    }

    public mutating func removeAgent(id: String) {
        allAgents.removeValue(forKey: id)
    }

    public mutating func replaceDetectedAgents(
        fromSource source: AgentSourceKind,
        agents: [AgentInstance]
    ) {
        let keysToRemove = allAgents.compactMap { key, existing -> String? in
            guard existing.source == source else { return nil }
            if source != .agyCLI && (existing.source == .agyCLI || existing.isDeepIntegrated) {
                return nil
            }
            return key
        }
        for key in keysToRemove {
            allAgents.removeValue(forKey: key)
        }

        for agent in agents {
            if let existing = allAgents[agent.id],
               existing.source == .agyCLI,
               existing.isDeepIntegrated,
               !agent.isDeepIntegrated {
                continue
            }
            allAgents[agent.id] = agent
        }
    }

    @discardableResult
    public mutating func enqueueApproval(
        _ request: ApprovalRequest,
        now: Date = Date()
    ) -> ApprovalResponse? {
        if policyEngine.matches(request) {
            return ApprovalResponse(
                requestID: request.id,
                decision: .allowOnce,
                reason: "Auto-approved by similar approval rule",
                permissionOverrides: [policyEngine.permissionOverrideToken(for: request)],
                decidedAt: now
            )
        }

        if !approvalQueue.contains(where: { $0.id == request.id }) {
            approvalQueue.append(request)
        }

        if !isApprovalPresentationActive {
            presentationMode = .alertPeek(request)
        }

        return nil
    }

    @discardableResult
    public mutating func advanceAlertPeekToApproval(requestID: String) -> Bool {
        guard case .alertPeek(let active) = presentationMode,
              active.id == requestID,
              approvalQueue.contains(where: { $0.id == requestID }) else {
            return false
        }
        presentationMode = .approval(active)
        return true
    }

    @discardableResult
    public mutating func openApproval(id requestID: String) -> Bool {
        guard let target = approvalQueue.first(where: { $0.id == requestID }) else {
            return false
        }
        presentationMode = .approval(target)
        return true
    }

    @discardableResult
    public mutating func resolveCurrentApproval(
        decision: ApprovalDecisionKind,
        reason: String? = nil,
        now: Date = Date()
    ) -> ApprovalResponse? {
        let targetRequest: ApprovalRequest
        switch presentationMode {
        case .approval(let active), .alertPeek(let active):
            targetRequest = active
        default:
            guard let first = approvalQueue.first else {
                return nil
            }
            targetRequest = first
        }

        approvalQueue.removeAll { $0.id == targetRequest.id }

        let permissionOverrides: [String]
        let banner: ConfirmationBanner

        switch decision {
        case .allowOnce:
            permissionOverrides = []
            banner = ConfirmationBanner(
                title: "已允许一次",
                subtitle: "\(targetRequest.agentName) · \(targetRequest.toolName)",
                isApproved: true
            )
        case .allowSimilar:
            _ = policyEngine.addRule(for: targetRequest)
            let token = policyEngine.permissionOverrideToken(for: targetRequest)
            permissionOverrides = [token]
            banner = ConfirmationBanner(
                title: "已允许同类操作",
                subtitle: token,
                isApproved: true
            )
        case .deny:
            permissionOverrides = []
            banner = ConfirmationBanner(
                title: "已拒绝操作",
                subtitle: reason ?? "\(targetRequest.agentName) · \(targetRequest.toolName)",
                isApproved: false
            )
        }

        presentationMode = .confirmation(banner)
        return ApprovalResponse(
            requestID: targetRequest.id,
            decision: decision,
            reason: reason,
            permissionOverrides: permissionOverrides,
            decidedAt: now
        )
    }

    public mutating func finishConfirmation() {
        guard case .confirmation = presentationMode else {
            return
        }
        if let next = approvalQueue.first {
            presentationMode = .approval(next)
        } else {
            presentationMode = .collapsed
        }
    }

    @discardableResult
    public mutating func pushExtensionNotice(_ notice: ExtensionNotice) -> Bool {
        extensionNotices.removeAll { $0.id == notice.id }
        extensionNotices.insert(notice, at: 0)
        if extensionNotices.count > Self.maxStoredNotices {
            extensionNotices = Array(extensionNotices.prefix(Self.maxStoredNotices))
        }

        if case .extensionAlert(let active) = presentationMode, active.id == notice.id {
            presentationMode = .extensionAlert(notice)
            return false
        }

        if notice.autoExpand && !isApprovalPresentationActive && approvalQueue.isEmpty {
            presentationMode = .extensionAlert(notice)
            return true
        }

        return false
    }

    public mutating func collapseExtensionAlert(id: String? = nil) {
        guard case .extensionAlert(let active) = presentationMode else {
            return
        }
        if let id, active.id != id {
            return
        }
        if let next = approvalQueue.first {
            presentationMode = .approval(next)
        } else {
            presentationMode = .collapsed
        }
    }

    public mutating func dismissExtensionNotice(id: String) {
        extensionNotices.removeAll { $0.id == id }
        if case .extensionAlert(let active) = presentationMode, active.id == id {
            if let next = approvalQueue.first {
                presentationMode = .approval(next)
            } else {
                presentationMode = .collapsed
            }
        }
    }

    public mutating func clearUnhandledNotices() {
        extensionNotices.removeAll()
        if case .extensionAlert = presentationMode {
            if let next = approvalQueue.first {
                presentationMode = .approval(next)
            } else {
                presentationMode = .collapsed
            }
        }
    }

    public mutating func toggleExpanded() {
        switch presentationMode {
        case .expanded:
            presentationMode = .collapsed
        case .alertPeek(let active):
            presentationMode = .approval(active)
        case .approval, .confirmation:
            return
        case .collapsed, .extensionAlert:
            presentationMode = .expanded(selectedTab)
        }
    }

    public mutating func selectTab(_ tab: DockTab) {
        selectedTab = tab
        if case .expanded = presentationMode {
            presentationMode = .expanded(tab)
        }
    }

    public mutating func collapse() {
        presentationMode = .collapsed
    }
}

@MainActor
@Observable
public final class IslandStore {
    public private(set) var state: IslandState
    public private(set) var isExtensionAlertHovered: Bool = false
    public var onApprovalDecision: (@Sendable (ApprovalResponse) async -> Void)?
    public var onExtensionAlertPresented: (@MainActor (ExtensionNotice) -> Void)?

    private let alertPeekDuration: Duration
    private let confirmationDuration: Duration
    private let extensionAutoDismissDuration: Duration
    private var alertPeekTask: Task<Void, Never>?
    private var confirmationTask: Task<Void, Never>?
    private var extensionAlertTask: Task<Void, Never>?

    public init(
        initialState: IslandState = IslandState(),
        alertPeekDuration: Duration = .milliseconds(280),
        confirmationDuration: Duration = .milliseconds(950),
        extensionAutoDismissDuration: Duration = .seconds(5),
        onApprovalDecision: (@Sendable (ApprovalResponse) async -> Void)? = nil,
        onExtensionAlertPresented: (@MainActor (ExtensionNotice) -> Void)? = nil
    ) {
        self.state = initialState
        self.alertPeekDuration = alertPeekDuration
        self.confirmationDuration = confirmationDuration
        self.extensionAutoDismissDuration = extensionAutoDismissDuration
        self.onApprovalDecision = onApprovalDecision
        self.onExtensionAlertPresented = onExtensionAlertPresented
    }

    public var allAgents: [String: AgentInstance] { state.allAgents }
    public var approvalQueue: [ApprovalRequest] { state.approvalQueue }
    public var extensionNotices: [ExtensionNotice] { state.extensionNotices }
    public var policyEngine: ApprovalPolicyEngine { state.policyEngine }
    public var presentationMode: IslandPresentationMode { state.presentationMode }
    public var selectedTab: DockTab { state.selectedTab }
    public var visibleRunningAgents: [AgentInstance] { state.visibleRunningAgents }
    public var collapsedRunningCompanies: [AICompany] { state.collapsedRunningCompanies }
    public var hasWorkingAgent: Bool { state.hasWorkingAgent }
    public var pendingApprovalCount: Int { state.pendingApprovalCount }
    public var unhandledNotices: [ExtensionNotice] { state.unhandledNotices }
    public var unhandledNoticeCount: Int { state.unhandledNoticeCount }
    public var totalUnhandledCount: Int { state.totalUnhandledCount }

    public var isAgySocketConnected: Bool {
        get { state.isAgySocketConnected }
        set { state.isAgySocketConnected = newValue }
    }

    public var isAgyHookInstalled: Bool {
        get { state.isAgyHookInstalled }
        set { state.isAgyHookInstalled = newValue }
    }

    public func upsertAgent(
        _ agent: AgentInstance,
        now: Date = Date(),
        emitCompletionAlert: Bool = true
    ) {
        let previousAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            previousAlertID = active.id
        } else {
            previousAlertID = nil
        }

        state.upsertAgent(agent, now: now, emitCompletionAlert: emitCompletionAlert)

        if case .extensionAlert(let presented) = state.presentationMode,
           presented.id != previousAlertID {
            handleNewExtensionAlertPresented(presented)
        }
    }

    public func removeAgent(id: String) {
        state.removeAgent(id: id)
    }

    public func replaceDetectedAgents(
        fromSource source: AgentSourceKind,
        agents: [AgentInstance]
    ) {
        state.replaceDetectedAgents(fromSource: source, agents: agents)
    }

    @discardableResult
    public func enqueueApproval(
        _ request: ApprovalRequest,
        now: Date = Date()
    ) -> ApprovalResponse? {
        if let autoResponse = state.enqueueApproval(request, now: now) {
            dispatchApprovalDecision(autoResponse)
            return autoResponse
        }

        if case .alertPeek(let active) = state.presentationMode, active.id == request.id {
            cancelExtensionAlertTask()
            isExtensionAlertHovered = false
            scheduleAlertPeekExpansion(for: active.id)
        }
        return nil
    }

    @discardableResult
    public func advanceAlertPeekToApproval(requestID: String) -> Bool {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        return state.advanceAlertPeekToApproval(requestID: requestID)
    }

    @discardableResult
    public func openApproval(id requestID: String) -> Bool {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelExtensionAlertTask()
        isExtensionAlertHovered = false
        return state.openApproval(id: requestID)
    }

    @discardableResult
    public func resolveCurrentApproval(
        decision: ApprovalDecisionKind,
        reason: String? = nil,
        now: Date = Date()
    ) -> ApprovalResponse? {
        alertPeekTask?.cancel()
        alertPeekTask = nil

        guard let response = state.resolveCurrentApproval(
            decision: decision,
            reason: reason,
            now: now
        ) else {
            return nil
        }

        dispatchApprovalDecision(response)
        scheduleConfirmationCompletion()
        return response
    }

    public func finishConfirmation() {
        confirmationTask?.cancel()
        confirmationTask = nil
        state.finishConfirmation()
    }

    public func pushExtensionNotice(_ notice: ExtensionNotice) {
        let didPresent = state.pushExtensionNotice(notice)
        if didPresent {
            handleNewExtensionAlertPresented(notice)
        }
    }

    public func setExtensionAlertHovered(_ hovered: Bool) {
        isExtensionAlertHovered = hovered
        if hovered {
            cancelExtensionAlertTask()
        } else if case .extensionAlert(let active) = state.presentationMode {
            scheduleExtensionAlertAutoDismiss(for: active.id)
        }
    }

    public func collapseExtensionAlert(id: String? = nil) {
        let wasShowingTarget: Bool
        if case .extensionAlert(let active) = state.presentationMode {
            wasShowingTarget = (id == nil || active.id == id)
        } else {
            wasShowingTarget = false
        }
        if wasShowingTarget || id == nil {
            cancelExtensionAlertTask()
        }
        state.collapseExtensionAlert(id: id)
        if wasShowingTarget {
            isExtensionAlertHovered = false
        }
    }

    public func dismissExtensionNotice(id: String) {
        let wasShowingTarget: Bool
        if case .extensionAlert(let active) = state.presentationMode, active.id == id {
            wasShowingTarget = true
            cancelExtensionAlertTask()
        } else {
            wasShowingTarget = false
        }
        state.dismissExtensionNotice(id: id)
        if wasShowingTarget {
            isExtensionAlertHovered = false
        }
    }

    public func clearUnhandledNotices() {
        if case .extensionAlert = state.presentationMode {
            cancelExtensionAlertTask()
            isExtensionAlertHovered = false
        }
        state.clearUnhandledNotices()
    }

    public func toggleExpanded() {
        if case .alertPeek = state.presentationMode {
            alertPeekTask?.cancel()
            alertPeekTask = nil
        } else if case .extensionAlert = state.presentationMode {
            cancelExtensionAlertTask()
            isExtensionAlertHovered = false
        }
        state.toggleExpanded()
    }

    public func selectTab(_ tab: DockTab) {
        state.selectTab(tab)
    }

    public func collapse() {
        let wasExtensionAlert: Bool
        if case .extensionAlert = state.presentationMode {
            wasExtensionAlert = true
        } else {
            wasExtensionAlert = false
        }
        cancelPendingTransitions()
        if wasExtensionAlert {
            isExtensionAlertHovered = false
        }
        state.collapse()
    }

    public func cancelPendingTransitions() {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        confirmationTask?.cancel()
        confirmationTask = nil
        cancelExtensionAlertTask()
    }

    private func handleNewExtensionAlertPresented(_ notice: ExtensionNotice) {
        scheduleExtensionAlertAutoDismiss(for: notice.id)
        onExtensionAlertPresented?(notice)
    }

    private func cancelExtensionAlertTask() {
        extensionAlertTask?.cancel()
        extensionAlertTask = nil
    }

    private func scheduleExtensionAlertAutoDismiss(for noticeID: String) {
        cancelExtensionAlertTask()
        guard !isExtensionAlertHovered else {
            return
        }
        let duration = extensionAutoDismissDuration
        extensionAlertTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.collapseExtensionAlert(id: noticeID)
        }
    }

    private func scheduleAlertPeekExpansion(for requestID: String) {
        alertPeekTask?.cancel()
        let duration = alertPeekDuration
        alertPeekTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.advanceAlertPeekToApproval(requestID: requestID)
        }
    }

    private func scheduleConfirmationCompletion() {
        confirmationTask?.cancel()
        let duration = confirmationDuration
        confirmationTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.finishConfirmation()
        }
    }

    private func dispatchApprovalDecision(_ response: ApprovalResponse) {
        guard let callback = onApprovalDecision else { return }
        Task {
            await callback(response)
        }
    }
}
