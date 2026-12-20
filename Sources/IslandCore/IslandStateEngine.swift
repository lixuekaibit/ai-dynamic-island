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
        allAgents.values
            .filter { $0.status.isLiveRunning }
            .sorted { lhs, rhs in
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

    public var pendingApprovalCount: Int {
        approvalQueue.count
    }

    public var isApprovalPresentationActive: Bool {
        switch presentationMode {
        case .alertPeek, .approval, .confirmation:
            return true
        case .collapsed, .expanded, .extensionAlert:
            return false
        }
    }

    public mutating func upsertAgent(_ agent: AgentInstance) {
        allAgents[agent.id] = agent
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

    public mutating func pushExtensionNotice(_ notice: ExtensionNotice) {
        extensionNotices.removeAll { $0.id == notice.id }
        extensionNotices.insert(notice, at: 0)
        if extensionNotices.count > Self.maxStoredNotices {
            extensionNotices = Array(extensionNotices.prefix(Self.maxStoredNotices))
        }

        if notice.autoExpand && !isApprovalPresentationActive && approvalQueue.isEmpty {
            presentationMode = .extensionAlert(notice)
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
    public var onApprovalDecision: (@Sendable (ApprovalResponse) async -> Void)?

    private let alertPeekDuration: Duration
    private let confirmationDuration: Duration
    private var alertPeekTask: Task<Void, Never>?
    private var confirmationTask: Task<Void, Never>?

    public init(
        initialState: IslandState = IslandState(),
        alertPeekDuration: Duration = .milliseconds(280),
        confirmationDuration: Duration = .milliseconds(950),
        onApprovalDecision: (@Sendable (ApprovalResponse) async -> Void)? = nil
    ) {
        self.state = initialState
        self.alertPeekDuration = alertPeekDuration
        self.confirmationDuration = confirmationDuration
        self.onApprovalDecision = onApprovalDecision
    }

    public var allAgents: [String: AgentInstance] { state.allAgents }
    public var approvalQueue: [ApprovalRequest] { state.approvalQueue }
    public var extensionNotices: [ExtensionNotice] { state.extensionNotices }
    public var policyEngine: ApprovalPolicyEngine { state.policyEngine }
    public var presentationMode: IslandPresentationMode { state.presentationMode }
    public var selectedTab: DockTab { state.selectedTab }
    public var visibleRunningAgents: [AgentInstance] { state.visibleRunningAgents }
    public var collapsedRunningCompanies: [AICompany] { state.collapsedRunningCompanies }
    public var pendingApprovalCount: Int { state.pendingApprovalCount }

    public var isAgySocketConnected: Bool {
        get { state.isAgySocketConnected }
        set { state.isAgySocketConnected = newValue }
    }

    public var isAgyHookInstalled: Bool {
        get { state.isAgyHookInstalled }
        set { state.isAgyHookInstalled = newValue }
    }

    public func upsertAgent(_ agent: AgentInstance) {
        state.upsertAgent(agent)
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
        state.pushExtensionNotice(notice)
    }

    public func dismissExtensionNotice(id: String) {
        state.dismissExtensionNotice(id: id)
    }

    public func toggleExpanded() {
        if case .alertPeek = state.presentationMode {
            alertPeekTask?.cancel()
            alertPeekTask = nil
        }
        state.toggleExpanded()
    }

    public func selectTab(_ tab: DockTab) {
        state.selectTab(tab)
    }

    public func collapse() {
        cancelPendingTransitions()
        state.collapse()
    }

    public func cancelPendingTransitions() {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        confirmationTask?.cancel()
        confirmationTask = nil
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
