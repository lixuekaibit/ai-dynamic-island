import Foundation
import Observation

public enum ReturnResumeOutcome: Equatable, Sendable {
    case none
    case resumedLiveApproval(ApprovalRequest)
    case openedUnhandledQueue(retainedCount: Int, noticeCount: Int)
}

public struct InFlightToolRecord: Equatable, Sendable {
    public var toolCallID: String
    public var agentID: String
    public var agentName: String
    public var company: AICompany
    public var conversationID: String
    public var toolName: String
    public var preview: String
    public var workingDirectory: String?
    public var agentPID: Int32?
    public var baselineChildPIDs: Set<Int32>
    public var isCommandTool: Bool
    public var mayRequireApproval: Bool
    public var startedAt: Date
    public var hasNotifiedStall: Bool
    public var observedChildProcess: Bool

    public init(
        toolCallID: String,
        agentID: String,
        agentName: String,
        company: AICompany,
        conversationID: String,
        toolName: String,
        preview: String,
        workingDirectory: String? = nil,
        agentPID: Int32? = nil,
        baselineChildPIDs: Set<Int32> = [],
        isCommandTool: Bool,
        mayRequireApproval: Bool = true,
        startedAt: Date,
        hasNotifiedStall: Bool = false,
        observedChildProcess: Bool = false
    ) {
        self.toolCallID = toolCallID
        self.agentID = agentID
        self.agentName = agentName
        self.company = company
        self.conversationID = conversationID
        self.toolName = toolName
        self.preview = preview
        self.workingDirectory = workingDirectory
        self.agentPID = agentPID
        self.baselineChildPIDs = baselineChildPIDs
        self.isCommandTool = isCommandTool
        self.mayRequireApproval = mayRequireApproval
        self.startedAt = startedAt
        self.hasNotifiedStall = hasNotifiedStall
        self.observedChildProcess = observedChildProcess
    }
}

public struct IslandState: Equatable, Sendable {
    public static let maxStoredNotices = 50
    public static let maxRetainedApprovals = 50

    public var allAgents: [String: AgentInstance]
    public var approvalQueue: [ApprovalRequest]
    public var extensionNotices: [ExtensionNotice]
    public var policyEngine: ApprovalPolicyEngine
    public var presentationMode: IslandPresentationMode
    public var isAgySocketConnected: Bool
    public var isAgyHookInstalled: Bool
    public var selectedTab: DockTab
    public var retainedApprovals: [RetainedApprovalTask]
    public var isUserAway: Bool
    public var hasUnseenAwayTasks: Bool
    public var inFlightTools: [String: InFlightToolRecord]
    public var recentlyFinishedToolIDs: [String: Date]

    public init(
        allAgents: [String: AgentInstance] = [:],
        approvalQueue: [ApprovalRequest] = [],
        extensionNotices: [ExtensionNotice] = [],
        policyEngine: ApprovalPolicyEngine = ApprovalPolicyEngine(),
        presentationMode: IslandPresentationMode = .collapsed,
        isAgySocketConnected: Bool = false,
        isAgyHookInstalled: Bool = false,
        selectedTab: DockTab = .running,
        retainedApprovals: [RetainedApprovalTask] = [],
        isUserAway: Bool = false,
        hasUnseenAwayTasks: Bool = false,
        inFlightTools: [String: InFlightToolRecord] = [:],
        recentlyFinishedToolIDs: [String: Date] = [:]
    ) {
        self.allAgents = allAgents
        self.approvalQueue = approvalQueue
        self.extensionNotices = extensionNotices
        self.policyEngine = policyEngine
        self.presentationMode = presentationMode
        self.isAgySocketConnected = isAgySocketConnected
        self.isAgyHookInstalled = isAgyHookInstalled
        self.selectedTab = selectedTab
        self.retainedApprovals = retainedApprovals
        self.isUserAway = isUserAway
        self.hasUnseenAwayTasks = hasUnseenAwayTasks
        self.inFlightTools = inFlightTools
        self.recentlyFinishedToolIDs = recentlyFinishedToolIDs
    }

    public var visibleRunningAgents: [AgentInstance] {
        let liveAgents = allAgents.values.filter { $0.status.isLiveRunning }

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

        // Track live deep-integrated agy socket sessions so matching process-scanned
        // fallback agy rows are superseded in real time without losing idle terminals
        // after Stop or extra terminals in the same directory.
        struct DeepEntry {
            let index: Int
            let pid: Int32?
            let normalizedPath: String?
        }

        var deepEntries: [DeepEntry] = []
        for (index, agent) in sortedLive.enumerated()
        where agent.source == .agyCLI && agent.isDeepIntegrated {
            deepEntries.append(
                DeepEntry(
                    index: index,
                    pid: agent.processIdentifier,
                    normalizedPath: Self.normalizedWorkspacePath(agent.workspacePath)
                )
            )
        }

        var matchedDeepIndices = Set<Int>()
        var supersededIndices = Set<Int>()
        var enrichedDeepTerminalByIndex: [Int: TerminalSessionInfo] = [:]
        var stage1aCandidates: [(index: Int, path: String?)] = []

        // Stage 0: Exact PID match takes top priority and enriches terminal info with the
        // freshest scanned metadata (e.g. renamed Zellij pane titles).
        for (index, agent) in sortedLive.enumerated()
        where agent.source == .agyCLI && !agent.isDeepIntegrated {
            if let fallbackPID = agent.processIdentifier,
               let deepEntry = deepEntries.first(where: {
                   !matchedDeepIndices.contains($0.index) && $0.pid == fallbackPID
               }) {
                matchedDeepIndices.insert(deepEntry.index)
                supersededIndices.insert(index)
                if let scannedTerm = agent.terminalInfo {
                    let current = enrichedDeepTerminalByIndex[deepEntry.index]
                        ?? sortedLive[deepEntry.index].terminalInfo
                    enrichedDeepTerminalByIndex[deepEntry.index] = current?.enriched(with: scannedTerm)
                        ?? scannedTerm
                }
            } else {
                stage1aCandidates.append(
                    (index: index, path: Self.normalizedWorkspacePath(agent.workspacePath))
                )
            }
        }

        // Stage 1a: Prefer exact workspace matches before prefix matches so nested/sibling
        // workspaces stay accurate regardless of process sort order.
        var unmatchedFallbackEntries: [(index: Int, path: String?)] = []
        for entry in stage1aCandidates {
            if let fallbackPath = entry.path,
               let deepEntry = deepEntries.first(where: {
                   !matchedDeepIndices.contains($0.index) && $0.normalizedPath == fallbackPath
               }) {
                matchedDeepIndices.insert(deepEntry.index)
                supersededIndices.insert(entry.index)
                if let scannedTerm = sortedLive[entry.index].terminalInfo {
                    let current = enrichedDeepTerminalByIndex[deepEntry.index]
                        ?? sortedLive[deepEntry.index].terminalInfo
                    if current == nil || TerminalSessionInfo.nonEmpty(current?.paneTitle) == nil {
                        enrichedDeepTerminalByIndex[deepEntry.index] = current?.enriched(with: scannedTerm)
                            ?? scannedTerm
                    }
                }
            } else {
                unmatchedFallbackEntries.append(entry)
            }
        }

        // Stage 1b: Match remaining scoped fallbacks against parent/subdirectory deep sessions.
        var stillUnmatchedIndices: [Int] = []
        stillUnmatchedIndices.reserveCapacity(unmatchedFallbackEntries.count)
        for entry in unmatchedFallbackEntries {
            if let fallbackPath = entry.path,
               let deepEntry = deepEntries.first(where: {
                   guard !matchedDeepIndices.contains($0.index),
                         let deepPath = $0.normalizedPath else {
                       return false
                   }
                   return Self.pathsAreRelated(deepPath, fallbackPath)
               }) {
                matchedDeepIndices.insert(deepEntry.index)
                supersededIndices.insert(entry.index)
                if let scannedTerm = sortedLive[entry.index].terminalInfo {
                    let current = enrichedDeepTerminalByIndex[deepEntry.index]
                        ?? sortedLive[deepEntry.index].terminalInfo
                    if current == nil || TerminalSessionInfo.nonEmpty(current?.paneTitle) == nil {
                        enrichedDeepTerminalByIndex[deepEntry.index] = current?.enriched(with: scannedTerm)
                            ?? scannedTerm
                    }
                }
            } else {
                stillUnmatchedIndices.append(entry.index)
            }
        }

        // Stage 2: Supersede remaining unmatched fallback rows using unmatched deep sessions
        // (including cross-workspace resumed conversations) and unscoped deep sessions.
        let remainingUnmatchedDeepCount = deepEntries.count - matchedDeepIndices.count
        if remainingUnmatchedDeepCount > 0 && !stillUnmatchedIndices.isEmpty {
            for index in stillUnmatchedIndices.prefix(remainingUnmatchedDeepCount) {
                supersededIndices.insert(index)
            }
        }

        var result: [AgentInstance] = []
        result.reserveCapacity(sortedLive.count - supersededIndices.count)
        for (index, agent) in sortedLive.enumerated() where !supersededIndices.contains(index) {
            if let enrichedTerminal = enrichedDeepTerminalByIndex[index] {
                var enrichedAgent = agent
                enrichedAgent.terminalInfo = enrichedTerminal
                result.append(enrichedAgent)
            } else {
                result.append(agent)
            }
        }
        return result
    }

    private static func pathsAreRelated(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs {
            return true
        }
        let lhsPrefix = lhs == "/" ? "/" : lhs + "/"
        if rhs.hasPrefix(lhsPrefix) {
            return true
        }
        let rhsPrefix = rhs == "/" ? "/" : rhs + "/"
        return lhs.hasPrefix(rhsPrefix)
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

    public var retainedApprovalCount: Int {
        retainedApprovals.count
    }

    public var unhandledNotices: [ExtensionNotice] {
        extensionNotices
    }

    public var unhandledNoticeCount: Int {
        extensionNotices.count
    }

    public var totalUnhandledCount: Int {
        approvalQueue.count + retainedApprovals.count + extensionNotices.count
    }

    public var hasAnyPendingOrRetainedApprovals: Bool {
        !approvalQueue.isEmpty || !retainedApprovals.isEmpty
    }

    public var hasInFlightCommandTool: Bool {
        inFlightTools.values.contains { $0.isCommandTool && $0.mayRequireApproval && !$0.observedChildProcess }
    }

    public var savedApprovalRuleCount: Int {
        policyEngine.rules.count
    }

    public static func terminalWaitNoticeID(for toolCallID: String) -> String {
        "terminal-wait:\(toolCallID)"
    }

    public var currentApprovalIndex: Int? {
        switch presentationMode {
        case .approval(let active), .alertPeek(let active):
            return approvalQueue.firstIndex(where: { $0.id == active.id })
        default:
            return nil
        }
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
        var merged = agent
        if let previous {
            if merged.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                merged.workspacePath = previous.workspacePath
            }
            if merged.processIdentifier == nil {
                merged.processIdentifier = previous.processIdentifier
            }
            if merged.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                merged.bundleIdentifier = previous.bundleIdentifier
            }
            if let incomingTerm = merged.terminalInfo {
                if let prevTerm = previous.terminalInfo,
                   incomingTerm.canInheritMetadata(from: prevTerm) {
                    merged.terminalInfo = prevTerm.enriched(with: incomingTerm)
                }
            } else {
                merged.terminalInfo = previous.terminalInfo
            }
        }
        allAgents[merged.id] = merged

        if merged.status == .completed || merged.status == .error || merged.status == .idle {
            clearInFlightTools(forAgentID: merged.id)
        }

        guard emitCompletionAlert,
              let previous,
              previous.status.isWorking || previous.status == .waitingApproval,
              merged.status == .completed || merged.status == .error else {
            return
        }

        let isError = (merged.status == .error)
        let trimmedSubtitle = merged.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: String
        if !trimmedSubtitle.isEmpty {
            body = trimmedSubtitle
        } else if let workspacePath = merged.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !workspacePath.isEmpty {
            let folder = URL(fileURLWithPath: workspacePath).lastPathComponent
            let suffix = isError ? "执行异常" : "已完成本轮任务"
            body = (folder.isEmpty || folder == "/") ? suffix : "\(folder) \(suffix)"
        } else {
            body = isError ? "执行异常" : "已完成本轮任务"
        }

        let notice = ExtensionNotice(
            id: "completion:\(merged.id)",
            source: merged.name,
            title: isError ? "\(merged.name) 执行异常" : "\(merged.name) 已完成任务",
            body: body,
            badgeText: isError ? "执行异常" : "任务完成",
            company: merged.company,
            priority: isError ? .urgent : .high,
            style: isError ? .error : .completion,
            autoExpand: true,
            createdAt: now,
            actionLabel: merged.quickActionLabel,
            actionPayload: "focus-agent:\(merged.id)"
        )
        pushExtensionNotice(notice)
    }

    public mutating func removeAgent(id: String) {
        allAgents.removeValue(forKey: id)
    }

    @discardableResult
    public mutating func markAgentInterrupted(id: String, now: Date = Date()) -> Bool {
        guard var agent = allAgents[id], agent.status.isWorking else {
            return false
        }
        agent.status = .idle
        agent.lastUpdated = now
        allAgents[id] = agent
        clearInFlightTools(forAgentID: id)
        return true
    }

    public mutating func enrichDeepAgentTerminalInfo(from fallbackAgents: [AgentInstance]) {
        guard !fallbackAgents.isEmpty else { return }

        let deepIDs = allAgents.compactMap { id, agent -> String? in
            guard agent.source == .agyCLI,
                  agent.isDeepIntegrated,
                  agent.status.isLiveRunning else {
                return nil
            }
            return id
        }.sorted()
        guard !deepIDs.isEmpty else { return }

        var matchedDeepIDs = Set<String>()
        var matchedFallbackIndices = Set<Int>()

        func applyEnrichment(deepID: String, from fallback: AgentInstance) {
            guard var deepAgent = allAgents[deepID] else { return }
            var changed = false
            if let scannedTerm = fallback.terminalInfo {
                let mergedTerm = deepAgent.terminalInfo?.enriched(with: scannedTerm) ?? scannedTerm
                if mergedTerm != deepAgent.terminalInfo {
                    deepAgent.terminalInfo = mergedTerm
                    changed = true
                }
            }
            if deepAgent.processIdentifier == nil, let pid = fallback.processIdentifier {
                deepAgent.processIdentifier = pid
                changed = true
            }
            if changed {
                allAgents[deepID] = deepAgent
            }
            matchedDeepIDs.insert(deepID)
        }

        // Priority 1: Exact processIdentifier match.
        for deepID in deepIDs {
            guard let pid = allAgents[deepID]?.processIdentifier else { continue }
            if let fallbackIndex = fallbackAgents.indices.first(where: {
                !matchedFallbackIndices.contains($0) && fallbackAgents[$0].processIdentifier == pid
            }) {
                matchedFallbackIndices.insert(fallbackIndex)
                applyEnrichment(deepID: deepID, from: fallbackAgents[fallbackIndex])
            }
        }

        // Priority 2: Matching non-empty (multiplexer, multiplexerSession, paneID).
        for deepID in deepIDs where !matchedDeepIDs.contains(deepID) {
            guard let deepTerm = allAgents[deepID]?.terminalInfo,
                  TerminalSessionInfo.nonEmpty(deepTerm.paneID) != nil else {
                continue
            }
            if let fallbackIndex = fallbackAgents.indices.first(where: { idx in
                guard !matchedFallbackIndices.contains(idx),
                      let fbTerm = fallbackAgents[idx].terminalInfo else {
                    return false
                }
                return deepTerm.matchesPane(of: fbTerm)
            }) {
                matchedFallbackIndices.insert(fallbackIndex)
                applyEnrichment(deepID: deepID, from: fallbackAgents[fallbackIndex])
            }
        }

        // Priority 3: Unique standardized workspacePath match across remaining unmatched rows.
        var unmatchedDeepByPath: [String: [String]] = [:]
        for deepID in deepIDs where !matchedDeepIDs.contains(deepID) {
            if let path = Self.normalizedWorkspacePath(allAgents[deepID]?.workspacePath) {
                unmatchedDeepByPath[path, default: []].append(deepID)
            }
        }

        var unmatchedFallbackByPath: [String: [Int]] = [:]
        for idx in fallbackAgents.indices where !matchedFallbackIndices.contains(idx) {
            if let path = Self.normalizedWorkspacePath(fallbackAgents[idx].workspacePath) {
                unmatchedFallbackByPath[path, default: []].append(idx)
            }
        }

        for (path, matchingDeepIDs) in unmatchedDeepByPath where matchingDeepIDs.count == 1 {
            guard let matchingFallbacks = unmatchedFallbackByPath[path],
                  matchingFallbacks.count == 1 else {
                continue
            }
            let fallbackIndex = matchingFallbacks[0]
            matchedFallbackIndices.insert(fallbackIndex)
            applyEnrichment(deepID: matchingDeepIDs[0], from: fallbackAgents[fallbackIndex])
        }
    }

    public mutating func pruneOrphanedDeepAgySessions(
        liveFallbackAgyAgents: [AgentInstance],
        excludingIDs: Set<String> = [],
        now: Date = Date(),
        graceInterval: TimeInterval = 5.0
    ) {
        let liveFallbackPIDs = Set(liveFallbackAgyAgents.compactMap(\.processIdentifier))
        let pendingApprovalAgentIDs = Set(approvalQueue.map(\.agentID))

        let staleIDs = allAgents.compactMap { id, agent -> String? in
            guard agent.source == .agyCLI,
                  agent.isDeepIntegrated,
                  !excludingIDs.contains(id),
                  agent.status.isLiveRunning else {
                return nil
            }
            if let pid = agent.processIdentifier {
                if !liveFallbackPIDs.contains(pid) && !pendingApprovalAgentIDs.contains(id) {
                    return id
                }
                return nil
            }
            // Without a PID, only prune when no interactive agy OS processes exist at all,
            // so a cross-workspace resumed conversation is never falsely pruned.
            guard liveFallbackAgyAgents.isEmpty,
                  agent.status != .waitingApproval,
                  !pendingApprovalAgentIDs.contains(id),
                  now.timeIntervalSince(agent.lastUpdated) >= graceInterval else {
                return nil
            }
            return id
        }
        for id in staleIDs {
            allAgents.removeValue(forKey: id)
            clearInFlightTools(forAgentID: id)
        }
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

        if isUserAway {
            hasUnseenAwayTasks = true
            return nil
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
    public mutating func selectNextApproval() -> ApprovalRequest? {
        guard !approvalQueue.isEmpty else { return nil }
        let nextIndex: Int
        if let currentIndex = currentApprovalIndex {
            nextIndex = (currentIndex + 1) % approvalQueue.count
        } else {
            nextIndex = 0
        }
        let target = approvalQueue[nextIndex]
        presentationMode = .approval(target)
        return target
    }

    @discardableResult
    public mutating func selectPreviousApproval() -> ApprovalRequest? {
        guard !approvalQueue.isEmpty else { return nil }
        let previousIndex: Int
        if let currentIndex = currentApprovalIndex {
            previousIndex = (currentIndex - 1 + approvalQueue.count) % approvalQueue.count
        } else {
            previousIndex = approvalQueue.count - 1
        }
        let target = approvalQueue[previousIndex]
        presentationMode = .approval(target)
        return target
    }

    public mutating func deferCurrentApproval(markAway: Bool = false) {
        switch presentationMode {
        case .approval, .alertPeek:
            presentationMode = .collapsed
            if markAway {
                hasUnseenAwayTasks = true
            }
        default:
            if markAway && !approvalQueue.isEmpty {
                hasUnseenAwayTasks = true
            }
        }
    }

    public mutating func openApprovalQueueOverview() {
        selectedTab = .unhandled
        hasUnseenAwayTasks = false
        presentationMode = .expanded(.unhandled)
    }

    @discardableResult
    public mutating func resumePendingApprovals() -> Bool {
        hasUnseenAwayTasks = false
        if let first = approvalQueue.first {
            presentationMode = .approval(first)
            return true
        }
        if !retainedApprovals.isEmpty {
            selectedTab = .unhandled
            presentationMode = .expanded(.unhandled)
            return true
        }
        return false
    }

    @discardableResult
    public mutating func resolveCurrentApprovalCascade(
        decision: ApprovalDecisionKind,
        reason: String? = nil,
        now: Date = Date()
    ) -> [ApprovalResponse] {
        let targetRequest: ApprovalRequest
        switch presentationMode {
        case .approval(let active), .alertPeek(let active):
            targetRequest = active
        default:
            guard let first = approvalQueue.first else {
                return []
            }
            targetRequest = first
        }

        approvalQueue.removeAll { $0.id == targetRequest.id }
        var affectedAgentIDs: Set<String> = [targetRequest.agentID]
        var responses: [ApprovalResponse] = []

        let banner: ConfirmationBanner

        switch decision {
        case .allowOnce:
            banner = ConfirmationBanner(
                title: "已允许一次",
                subtitle: "\(targetRequest.agentName) · \(targetRequest.toolName)",
                isApproved: true
            )
            let exactOverrides = policyEngine
                .exactPermissionOverrideToken(for: targetRequest)
                .map { [$0] } ?? []
            responses.append(
                ApprovalResponse(
                    requestID: targetRequest.id,
                    decision: .allowOnce,
                    reason: reason,
                    permissionOverrides: exactOverrides,
                    decidedAt: now
                )
            )
        case .allowSimilar:
            _ = policyEngine.addRule(for: targetRequest)
            let token = policyEngine.permissionOverrideToken(for: targetRequest)
            responses.append(
                ApprovalResponse(
                    requestID: targetRequest.id,
                    decision: .allowSimilar,
                    reason: reason,
                    permissionOverrides: [token],
                    decidedAt: now
                )
            )

            let cascaded = sweepMatchingLiveApprovals(token: token, now: now)
            for response in cascaded.responses {
                responses.append(response)
            }
            affectedAgentIDs.formUnion(cascaded.agentIDs)

            let subtitle = cascaded.responses.isEmpty
                ? token
                : "\(token) · 同步放行 \(cascaded.responses.count) 项队列"
            banner = ConfirmationBanner(
                title: "已允许同类操作",
                subtitle: subtitle,
                isApproved: true
            )
        case .deny:
            banner = ConfirmationBanner(
                title: "已拒绝操作",
                subtitle: reason ?? "\(targetRequest.agentName) · \(targetRequest.toolName)",
                isApproved: false
            )
            responses.append(
                ApprovalResponse(
                    requestID: targetRequest.id,
                    decision: .deny,
                    reason: reason,
                    permissionOverrides: [],
                    decidedAt: now
                )
            )
        }

        syncWaitingAgentStatuses(for: affectedAgentIDs, now: now)
        presentationMode = .confirmation(banner)
        return responses
    }

    @discardableResult
    public mutating func resolveCurrentApproval(
        decision: ApprovalDecisionKind,
        reason: String? = nil,
        now: Date = Date()
    ) -> ApprovalResponse? {
        resolveCurrentApprovalCascade(decision: decision, reason: reason, now: now).first
    }

    @discardableResult
    public mutating func resolveAllPendingApprovals(
        decision: ApprovalDecisionKind,
        reason: String? = nil,
        now: Date = Date()
    ) -> [ApprovalResponse] {
        guard !approvalQueue.isEmpty else { return [] }

        let pending = approvalQueue
        approvalQueue.removeAll()
        let affectedAgentIDs = Set(pending.map(\.agentID))

        var responses: [ApprovalResponse] = []
        responses.reserveCapacity(pending.count)

        for request in pending {
            let overrides: [String]
            switch decision {
            case .allowSimilar:
                _ = policyEngine.addRule(for: request)
                overrides = [policyEngine.permissionOverrideToken(for: request)]
            case .allowOnce, .deny:
                overrides = []
            }
            responses.append(
                ApprovalResponse(
                    requestID: request.id,
                    decision: decision,
                    reason: reason,
                    permissionOverrides: overrides,
                    decidedAt: now
                )
            )
        }

        syncWaitingAgentStatuses(for: affectedAgentIDs, now: now)

        let banner: ConfirmationBanner
        switch decision {
        case .allowOnce:
            banner = ConfirmationBanner(
                title: "已批量允许 \(pending.count) 项",
                subtitle: "全部待审批任务已放行",
                isApproved: true
            )
        case .allowSimilar:
            banner = ConfirmationBanner(
                title: "已批量允许同类 \(pending.count) 项",
                subtitle: "已为全部任务添加同类规则",
                isApproved: true
            )
        case .deny:
            banner = ConfirmationBanner(
                title: "已全部拒绝 \(pending.count) 项",
                subtitle: reason ?? "全部待审批任务已拒绝",
                isApproved: false
            )
        }

        presentationMode = .confirmation(banner)
        return responses
    }

    @discardableResult
    public mutating func retainApproval(
        id: String,
        reason: RetainedApprovalReason,
        now: Date = Date()
    ) -> RetainedApprovalTask? {
        guard let index = approvalQueue.firstIndex(where: { $0.id == id }) else {
            return nil
        }

        let request = approvalQueue.remove(at: index)
        syncWaitingAgentStatuses(for: [request.agentID], now: now)

        let retainedTask = RetainedApprovalTask(
            request: request,
            retainedAt: now,
            reason: reason,
            policyPreApproved: false
        )

        retainedApprovals.removeAll { $0.id == request.id }
        retainedApprovals.insert(retainedTask, at: 0)
        if retainedApprovals.count > Self.maxRetainedApprovals {
            retainedApprovals = Array(retainedApprovals.prefix(Self.maxRetainedApprovals))
        }
        hasUnseenAwayTasks = true

        switch presentationMode {
        case .approval(let active), .alertPeek(let active):
            if active.id == request.id {
                if !isUserAway, let next = approvalQueue.first {
                    presentationMode = .approval(next)
                } else {
                    presentationMode = .collapsed
                }
            }
        default:
            break
        }

        return retainedTask
    }

    @discardableResult
    public mutating func expireStaleApprovals(now: Date = Date()) -> [RetainedApprovalTask] {
        let expiredIDs = approvalQueue.filter { $0.isExpired(at: now) }.map(\.id)
        var retained: [RetainedApprovalTask] = []
        retained.reserveCapacity(expiredIDs.count)
        for id in expiredIDs {
            if let task = retainApproval(id: id, reason: .timedOut, now: now) {
                retained.append(task)
            }
        }
        return retained
    }

    @discardableResult
    public mutating func preApproveSimilarForRetained(
        id: String,
        now: Date = Date()
    ) -> (rule: SimilarApprovalRule, cascadedLiveResponses: [ApprovalResponse])? {
        guard let target = retainedApprovals.first(where: { $0.id == id }) else {
            return nil
        }

        let rule = policyEngine.addRule(for: target.request)
        let token = policyEngine.permissionOverrideToken(for: target.request)

        for idx in retainedApprovals.indices {
            if retainedApprovals[idx].id == id || policyEngine.matches(retainedApprovals[idx].request) {
                retainedApprovals[idx].policyPreApproved = true
            }
        }

        let cascaded = sweepMatchingLiveApprovals(token: token, now: now)
        if !cascaded.agentIDs.isEmpty {
            syncWaitingAgentStatuses(for: cascaded.agentIDs, now: now)
        }

        let sweptIDs = Set(cascaded.responses.map(\.requestID))
        switch presentationMode {
        case .approval(let active), .alertPeek(let active):
            if sweptIDs.contains(active.id) {
                if !isUserAway, let next = approvalQueue.first {
                    presentationMode = .approval(next)
                } else {
                    presentationMode = .collapsed
                }
            }
        default:
            break
        }

        return (rule: rule, cascadedLiveResponses: cascaded.responses)
    }

    public mutating func dismissRetainedApproval(id: String) {
        retainedApprovals.removeAll { $0.id == id }
    }

    public mutating func clearRetainedApprovals() {
        retainedApprovals.removeAll()
    }

    public mutating func markUserAway() {
        isUserAway = true
        switch presentationMode {
        case .approval, .alertPeek:
            presentationMode = .collapsed
            hasUnseenAwayTasks = true
        default:
            if !approvalQueue.isEmpty {
                hasUnseenAwayTasks = true
            }
        }
    }

    @discardableResult
    public mutating func handleUserReturned(now: Date = Date()) -> ReturnResumeOutcome {
        isUserAway = false
        _ = expireStaleApprovals(now: now)

        let shouldOpenUnhandled = hasUnseenAwayTasks && (!retainedApprovals.isEmpty || !extensionNotices.isEmpty)
        hasUnseenAwayTasks = false

        guard case .collapsed = presentationMode else {
            return .none
        }

        if let first = approvalQueue.first {
            presentationMode = .approval(first)
            return .resumedLiveApproval(first)
        }

        if shouldOpenUnhandled {
            selectedTab = .unhandled
            presentationMode = .expanded(.unhandled)
            return .openedUnhandledQueue(
                retainedCount: retainedApprovals.count,
                noticeCount: extensionNotices.count
            )
        }

        return .none
    }

    public mutating func handleToolActivity(
        _ event: ToolActivityEvent,
        baselineChildPIDs: Set<Int32> = []
    ) {
        let trimmedID = event.toolCallID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return }

        switch event.phase {
        case .started:
            if !event.mayRequireApproval || ApprovalRiskClassifier.isNonInteractiveSafeTool(event.toolName) {
                return
            }
            // Protect against out-of-order socket delivery where PostToolUse beats PreToolUse.
            if let finishedAt = recentlyFinishedToolIDs[trimmedID],
               event.timestamp <= finishedAt.addingTimeInterval(5.0) {
                return
            }
            inFlightTools[trimmedID] = InFlightToolRecord(
                toolCallID: trimmedID,
                agentID: event.agentID,
                agentName: event.agentName,
                company: event.company,
                conversationID: event.conversationID,
                toolName: event.toolName,
                preview: event.preview,
                workingDirectory: event.workingDirectory,
                agentPID: event.agentPID,
                baselineChildPIDs: baselineChildPIDs,
                isCommandTool: event.isCommandTool,
                mayRequireApproval: event.mayRequireApproval,
                startedAt: event.timestamp
            )
        case .finished:
            recentlyFinishedToolIDs[trimmedID] = event.timestamp
            if recentlyFinishedToolIDs.count > 64 {
                let cutoff = event.timestamp.addingTimeInterval(-30)
                recentlyFinishedToolIDs = recentlyFinishedToolIDs.filter { $0.value >= cutoff }
            }
            inFlightTools.removeValue(forKey: trimmedID)
            dismissExtensionNotice(id: Self.terminalWaitNoticeID(for: trimmedID))
        }
    }

    @discardableResult
    public mutating func detectStalledTools(
        now: Date = Date(),
        nonCommandThreshold: TimeInterval = 1.5,
        commandThreshold: TimeInterval = 1.5,
        agentHasActiveChildProcess: (String) -> Bool = { _ in false }
    ) -> [ExtensionNotice] {
        detectStalledTools(
            now: now,
            nonCommandThreshold: nonCommandThreshold,
            commandThreshold: commandThreshold,
            recordHasNewChildProcess: { record in
                agentHasActiveChildProcess(record.agentID)
            }
        )
    }

    @discardableResult
    public mutating func detectStalledTools(
        now: Date = Date(),
        nonCommandThreshold: TimeInterval = 1.5,
        commandThreshold: TimeInterval = 1.5,
        recordHasNewChildProcess: (InFlightToolRecord) -> Bool
    ) -> [ExtensionNotice] {
        guard !inFlightTools.isEmpty else { return [] }

        let liveApprovalIDs = Set(approvalQueue.map(\.id))
        let sortedIDs = inFlightTools.keys.sorted()
        var generatedNotices: [ExtensionNotice] = []

        for id in sortedIDs {
            guard var record = inFlightTools[id] else { continue }
            if !record.mayRequireApproval || ApprovalRiskClassifier.isNonInteractiveSafeTool(record.toolName) {
                continue
            }
            if liveApprovalIDs.contains(record.toolCallID) {
                continue
            }

            if record.isCommandTool {
                if record.observedChildProcess {
                    continue
                }
                if recordHasNewChildProcess(record) {
                    record.observedChildProcess = true
                    inFlightTools[id] = record
                    if record.hasNotifiedStall {
                        dismissExtensionNotice(id: Self.terminalWaitNoticeID(for: record.toolCallID))
                    }
                    continue
                }
                if record.hasNotifiedStall {
                    continue
                }
                guard now.timeIntervalSince(record.startedAt) >= commandThreshold else { continue }
            } else {
                if record.hasNotifiedStall {
                    continue
                }
                guard now.timeIntervalSince(record.startedAt) >= nonCommandThreshold else { continue }
            }

            record.hasNotifiedStall = true
            inFlightTools[id] = record

            let previewText = record.preview.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = previewText.isEmpty || previewText == record.toolName
                ? record.toolName
                : "\(record.toolName) · \(previewText)"
            let notice = ExtensionNotice(
                id: Self.terminalWaitNoticeID(for: record.toolCallID),
                source: record.agentName,
                title: "\(record.agentName) 等待终端确认",
                body: body,
                badgeText: "终端待确认",
                company: record.company,
                priority: .urgent,
                style: .warning,
                autoExpand: true,
                persistUntilDismissed: true,
                createdAt: now,
                actionLabel: "聚焦终端",
                actionPayload: "focus-agent:\(record.agentID)"
            )
            _ = pushExtensionNotice(notice)
            generatedNotices.append(notice)
        }

        return generatedNotices
    }

    public mutating func clearSavedApprovalRules() {
        policyEngine = ApprovalPolicyEngine()
    }

    private mutating func clearInFlightTools(forAgentID agentID: String) {
        let matchingIDs = inFlightTools.values
            .filter { $0.agentID == agentID }
            .map(\.toolCallID)
        for toolCallID in matchingIDs {
            inFlightTools.removeValue(forKey: toolCallID)
            dismissExtensionNotice(id: Self.terminalWaitNoticeID(for: toolCallID))
        }
    }

    public func makePersistedSnapshot(now: Date = Date()) -> PersistedPendingTasksSnapshot {
        PersistedPendingTasksSnapshot(
            schemaVersion: 1,
            savedAt: now,
            activeApprovalsAtSave: approvalQueue,
            retainedApprovals: retainedApprovals,
            extensionNotices: extensionNotices,
            savedApprovalRules: policyEngine.rules
        )
    }

    public mutating func restorePersistedSnapshot(
        _ snapshot: PersistedPendingTasksSnapshot,
        now: Date = Date()
    ) {
        let promoted = snapshot.activeApprovalsAtSave.map { request in
            RetainedApprovalTask(
                request: request,
                retainedAt: now,
                reason: .appRestarted,
                policyPreApproved: false
            )
        }

        var seenRetainedIDs = Set<String>()
        var mergedRetained: [RetainedApprovalTask] = []
        for task in promoted + snapshot.retainedApprovals + retainedApprovals {
            if seenRetainedIDs.insert(task.id).inserted {
                mergedRetained.append(task)
            }
        }
        if mergedRetained.count > Self.maxRetainedApprovals {
            mergedRetained = Array(mergedRetained.prefix(Self.maxRetainedApprovals))
        }
        retainedApprovals = mergedRetained

        var seenNoticeIDs = Set<String>()
        var mergedNotices: [ExtensionNotice] = []
        for notice in extensionNotices + snapshot.extensionNotices {
            if seenNoticeIDs.insert(notice.id).inserted {
                mergedNotices.append(notice)
            }
        }
        if mergedNotices.count > Self.maxStoredNotices {
            mergedNotices = Array(mergedNotices.prefix(Self.maxStoredNotices))
        }
        extensionNotices = mergedNotices

        var seenRules = Set<SimilarApprovalRule>()
        var mergedRules: [SimilarApprovalRule] = []
        for rule in policyEngine.rules + snapshot.savedApprovalRules {
            if seenRules.insert(rule).inserted {
                mergedRules.append(rule)
            }
        }
        policyEngine = ApprovalPolicyEngine(rules: mergedRules)

        if !promoted.isEmpty {
            hasUnseenAwayTasks = true
        }
    }

    public mutating func finishConfirmation() {
        guard case .confirmation = presentationMode else {
            return
        }
        if !isUserAway, let next = approvalQueue.first {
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

        if isUserAway {
            if notice.autoExpand {
                hasUnseenAwayTasks = true
            }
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
        if !isUserAway, let next = approvalQueue.first {
            presentationMode = .approval(next)
        } else {
            presentationMode = .collapsed
        }
    }

    public mutating func dismissExtensionNotice(id: String) {
        extensionNotices.removeAll { $0.id == id }
        if case .extensionAlert(let active) = presentationMode, active.id == id {
            if !isUserAway, let next = approvalQueue.first {
                presentationMode = .approval(next)
            } else {
                presentationMode = .collapsed
            }
        }
    }

    public mutating func clearUnhandledNotices() {
        extensionNotices.removeAll()
        if case .extensionAlert = presentationMode {
            if !isUserAway, let next = approvalQueue.first {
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

    private mutating func sweepMatchingLiveApprovals(
        token: String,
        now: Date
    ) -> (responses: [ApprovalResponse], agentIDs: Set<String>) {
        var responses: [ApprovalResponse] = []
        var agentIDs = Set<String>()
        var remaining: [ApprovalRequest] = []
        remaining.reserveCapacity(approvalQueue.count)

        for candidate in approvalQueue {
            if policyEngine.matches(candidate) {
                agentIDs.insert(candidate.agentID)
                responses.append(
                    ApprovalResponse(
                        requestID: candidate.id,
                        decision: .allowOnce,
                        reason: "Auto-approved by similar approval rule",
                        permissionOverrides: [token],
                        decidedAt: now
                    )
                )
            } else {
                remaining.append(candidate)
            }
        }

        approvalQueue = remaining
        return (responses, agentIDs)
    }

    private mutating func syncWaitingAgentStatuses(for agentIDs: Set<String>, now: Date) {
        let stillWaitingIDs = Set(approvalQueue.map(\.agentID))
        for agentID in agentIDs where !stillWaitingIDs.contains(agentID) {
            guard var agent = allAgents[agentID], agent.status == .waitingApproval else {
                continue
            }
            agent.status = .active
            if agent.subtitle == AgentRunStatus.waitingApproval.localizedLabel {
                agent.subtitle = AgentRunStatus.active.localizedLabel
            }
            agent.lastUpdated = now
            allAgents[agentID] = agent
        }
    }
}

@MainActor
@Observable
public final class IslandStore {
    public private(set) var state: IslandState
    public private(set) var isExtensionAlertHovered: Bool = false
    public private(set) var isApprovalCardHovered: Bool = false
    public var onApprovalDecision: (@Sendable (ApprovalResponse) async -> Void)?
    public var onExtensionAlertPresented: (@MainActor (ExtensionNotice) -> Void)?
    public var onApprovalsResumed: (@MainActor (ReturnResumeOutcome) -> Void)?

    private let alertPeekDuration: Duration
    private let confirmationDuration: Duration
    private let extensionAutoDismissDuration: Duration
    private let approvalAutoParkDuration: Duration?
    private let approvalExpirationSweepInterval: Duration?
    private let persistence: PendingTasksPersistence?

    private var alertPeekTask: Task<Void, Never>?
    private var confirmationTask: Task<Void, Never>?
    private var extensionAlertTask: Task<Void, Never>?
    private var approvalAutoParkTask: Task<Void, Never>?
    private var approvalAutoParkRequestID: String?
    private var expirationSweepTask: Task<Void, Never>?
    private var approvalWallClockDeadlines: [String: Date] = [:]

    public init(
        initialState: IslandState = IslandState(),
        alertPeekDuration: Duration = .milliseconds(280),
        confirmationDuration: Duration = .milliseconds(950),
        extensionAutoDismissDuration: Duration = .seconds(5),
        approvalAutoParkDuration: Duration? = .seconds(25),
        approvalExpirationSweepInterval: Duration? = .seconds(1),
        persistence: PendingTasksPersistence? = nil,
        onApprovalDecision: (@Sendable (ApprovalResponse) async -> Void)? = nil,
        onExtensionAlertPresented: (@MainActor (ExtensionNotice) -> Void)? = nil,
        onApprovalsResumed: (@MainActor (ReturnResumeOutcome) -> Void)? = nil
    ) {
        self.state = initialState
        self.alertPeekDuration = alertPeekDuration
        self.confirmationDuration = confirmationDuration
        self.extensionAutoDismissDuration = extensionAutoDismissDuration
        self.approvalAutoParkDuration = approvalAutoParkDuration
        self.approvalExpirationSweepInterval = approvalExpirationSweepInterval
        self.persistence = persistence
        self.onApprovalDecision = onApprovalDecision
        self.onExtensionAlertPresented = onExtensionAlertPresented
        self.onApprovalsResumed = onApprovalsResumed
    }

    public var allAgents: [String: AgentInstance] { state.allAgents }
    public var approvalQueue: [ApprovalRequest] { state.approvalQueue }
    public var retainedApprovals: [RetainedApprovalTask] { state.retainedApprovals }
    public var extensionNotices: [ExtensionNotice] { state.extensionNotices }
    public var policyEngine: ApprovalPolicyEngine { state.policyEngine }
    public var presentationMode: IslandPresentationMode { state.presentationMode }
    public var selectedTab: DockTab { state.selectedTab }
    public var visibleRunningAgents: [AgentInstance] { state.visibleRunningAgents }
    public var collapsedRunningCompanies: [AICompany] { state.collapsedRunningCompanies }
    public var hasWorkingAgent: Bool { state.hasWorkingAgent }
    public var pendingApprovalCount: Int { state.pendingApprovalCount }
    public var retainedApprovalCount: Int { state.retainedApprovalCount }
    public var unhandledNotices: [ExtensionNotice] { state.unhandledNotices }
    public var unhandledNoticeCount: Int { state.unhandledNoticeCount }
    public var totalUnhandledCount: Int { state.totalUnhandledCount }
    public var hasAnyPendingOrRetainedApprovals: Bool { state.hasAnyPendingOrRetainedApprovals }
    public var inFlightTools: [String: InFlightToolRecord] { state.inFlightTools }
    public var hasInFlightCommandTool: Bool { state.hasInFlightCommandTool }
    public var savedApprovalRuleCount: Int { state.savedApprovalRuleCount }
    public var currentApprovalIndex: Int? { state.currentApprovalIndex }
    public var isUserAway: Bool { state.isUserAway }
    public var hasUnseenAwayTasks: Bool { state.hasUnseenAwayTasks }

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
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let previousAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            previousAlertID = active.id
        } else {
            previousAlertID = nil
        }

        state.upsertAgent(agent, now: now, emitCompletionAlert: emitCompletionAlert)
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices, now: now)

        if case .extensionAlert(let presented) = state.presentationMode,
           presented.id != previousAlertID {
            handleNewExtensionAlertPresented(presented)
        }
    }

    public func removeAgent(id: String) {
        state.removeAgent(id: id)
    }

    @discardableResult
    public func markAgentInterrupted(id: String, now: Date = Date()) -> Bool {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices
        let previousAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            previousAlertID = active.id
        } else {
            previousAlertID = nil
        }

        let changed = state.markAgentInterrupted(id: id, now: now)
        guard changed else { return false }

        let currentAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            currentAlertID = active.id
        } else {
            currentAlertID = nil
        }
        if previousAlertID != nil && currentAlertID == nil {
            cancelExtensionAlertTask()
            isExtensionAlertHovered = false
            syncApprovalAutoParkTimer()
        }

        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices, now: now)
        return true
    }

    public func enrichDeepAgentTerminalInfo(from fallbackAgents: [AgentInstance]) {
        state.enrichDeepAgentTerminalInfo(from: fallbackAgents)
    }

    public func pruneOrphanedDeepAgySessions(
        liveFallbackAgyAgents: [AgentInstance],
        excludingIDs: Set<String> = [],
        now: Date = Date(),
        graceInterval: TimeInterval = 5.0
    ) {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices
        let previousAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            previousAlertID = active.id
        } else {
            previousAlertID = nil
        }

        state.pruneOrphanedDeepAgySessions(
            liveFallbackAgyAgents: liveFallbackAgyAgents,
            excludingIDs: excludingIDs,
            now: now,
            graceInterval: graceInterval
        )

        let currentAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            currentAlertID = active.id
        } else {
            currentAlertID = nil
        }
        if previousAlertID != nil && currentAlertID == nil {
            cancelExtensionAlertTask()
            isExtensionAlertHovered = false
            syncApprovalAutoParkTimer()
        }

        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices, now: now)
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
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        if let autoResponse = state.enqueueApproval(request, now: now) {
            dispatchApprovalDecisions([autoResponse])
            return autoResponse
        }

        if state.approvalQueue.contains(where: { $0.id == request.id }),
           approvalWallClockDeadlines[request.id] == nil {
            let remaining = max(0, request.expiresAt.timeIntervalSince(now))
            approvalWallClockDeadlines[request.id] = Date().addingTimeInterval(remaining)
        }

        syncExpirationSweepTask()
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices, now: now)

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
        let advanced = state.advanceAlertPeekToApproval(requestID: requestID)
        if advanced {
            syncApprovalAutoParkTimer(restartForSameRequest: true)
        }
        return advanced
    }

    @discardableResult
    public func openApproval(id requestID: String) -> Bool {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelExtensionAlertTask()
        isExtensionAlertHovered = false
        let opened = state.openApproval(id: requestID)
        if opened {
            syncApprovalAutoParkTimer(restartForSameRequest: true)
        }
        return opened
    }

    @discardableResult
    public func selectNextApproval() -> ApprovalRequest? {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelExtensionAlertTask()
        isExtensionAlertHovered = false
        let target = state.selectNextApproval()
        if target != nil {
            syncApprovalAutoParkTimer(restartForSameRequest: true)
        }
        return target
    }

    @discardableResult
    public func selectPreviousApproval() -> ApprovalRequest? {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelExtensionAlertTask()
        isExtensionAlertHovered = false
        let target = state.selectPreviousApproval()
        if target != nil {
            syncApprovalAutoParkTimer(restartForSameRequest: true)
        }
        return target
    }

    public func deferCurrentApproval(markAway: Bool = false) {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelApprovalAutoParkTask()
        isApprovalCardHovered = false
        state.deferCurrentApproval(markAway: markAway)
    }

    public func openApprovalQueueOverview() {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelApprovalAutoParkTask()
        isApprovalCardHovered = false
        cancelExtensionAlertTask()
        isExtensionAlertHovered = false
        state.openApprovalQueueOverview()
    }

    @discardableResult
    public func resumePendingApprovals() -> Bool {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelExtensionAlertTask()
        isExtensionAlertHovered = false
        let resumed = state.resumePendingApprovals()
        syncApprovalAutoParkTimer(restartForSameRequest: true)
        return resumed
    }

    @discardableResult
    public func resolveCurrentApprovalCascade(
        decision: ApprovalDecisionKind,
        reason: String? = nil,
        now: Date = Date()
    ) -> [ApprovalResponse] {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices
        let prevRules = state.policyEngine.rules

        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelApprovalAutoParkTask()
        isApprovalCardHovered = false

        let responses = state.resolveCurrentApprovalCascade(
            decision: decision,
            reason: reason,
            now: now
        )
        guard !responses.isEmpty else {
            return []
        }

        pruneApprovalDeadlines()
        syncExpirationSweepTask()
        persistIfChanged(
            prevQueue: prevQueue,
            prevRetained: prevRetained,
            prevNotices: prevNotices,
            prevRules: prevRules,
            now: now
        )

        dispatchApprovalDecisions(responses)
        scheduleConfirmationCompletion()
        return responses
    }

    @discardableResult
    public func resolveCurrentApproval(
        decision: ApprovalDecisionKind,
        reason: String? = nil,
        now: Date = Date()
    ) -> ApprovalResponse? {
        resolveCurrentApprovalCascade(decision: decision, reason: reason, now: now).first
    }

    @discardableResult
    public func resolveAllPendingApprovals(
        decision: ApprovalDecisionKind,
        reason: String? = nil,
        now: Date = Date()
    ) -> [ApprovalResponse] {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices
        let prevRules = state.policyEngine.rules

        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelApprovalAutoParkTask()
        isApprovalCardHovered = false

        let responses = state.resolveAllPendingApprovals(
            decision: decision,
            reason: reason,
            now: now
        )
        guard !responses.isEmpty else {
            return []
        }

        pruneApprovalDeadlines()
        syncExpirationSweepTask()
        persistIfChanged(
            prevQueue: prevQueue,
            prevRetained: prevRetained,
            prevNotices: prevNotices,
            prevRules: prevRules,
            now: now
        )

        dispatchApprovalDecisions(responses)
        scheduleConfirmationCompletion()
        return responses
    }

    @discardableResult
    public func retainApproval(
        id: String,
        reason: RetainedApprovalReason,
        now: Date = Date()
    ) -> RetainedApprovalTask? {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let retained = state.retainApproval(id: id, reason: reason, now: now)
        guard retained != nil else { return nil }

        pruneApprovalDeadlines()
        syncExpirationSweepTask()
        syncApprovalAutoParkTimer()
        if case .approval = state.presentationMode {
            // keep hover state only if still showing the same card
        } else {
            isApprovalCardHovered = false
        }
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices, now: now)
        return retained
    }

    @discardableResult
    public func expireStaleApprovals(now: Date = Date()) -> [RetainedApprovalTask] {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let retained = state.expireStaleApprovals(now: now)
        guard !retained.isEmpty else { return [] }

        pruneApprovalDeadlines()
        syncExpirationSweepTask()
        syncApprovalAutoParkTimer()
        if case .approval = state.presentationMode {
            // still showing a live approval
        } else {
            isApprovalCardHovered = false
        }
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices, now: now)
        return retained
    }

    @discardableResult
    public func handleApprovalDisconnected(
        ids: [String],
        now: Date = Date()
    ) -> [RetainedApprovalTask] {
        var retained: [RetainedApprovalTask] = []
        for id in ids {
            guard let request = state.approvalQueue.first(where: { $0.id == id }) else {
                continue
            }
            let reason: RetainedApprovalReason = request.isExpired(at: now.addingTimeInterval(2))
                ? .timedOut
                : .clientDisconnected
            if let task = retainApproval(id: id, reason: reason, now: now) {
                retained.append(task)
            }
        }
        return retained
    }

    @discardableResult
    public func preApproveSimilarForRetained(
        id: String,
        now: Date = Date()
    ) -> (rule: SimilarApprovalRule, cascadedLiveResponses: [ApprovalResponse])? {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices
        let prevRules = state.policyEngine.rules

        guard let result = state.preApproveSimilarForRetained(id: id, now: now) else {
            return nil
        }

        pruneApprovalDeadlines()
        syncExpirationSweepTask()
        syncApprovalAutoParkTimer()
        if case .approval = state.presentationMode {
            // still showing a live approval
        } else {
            isApprovalCardHovered = false
        }
        persistIfChanged(
            prevQueue: prevQueue,
            prevRetained: prevRetained,
            prevNotices: prevNotices,
            prevRules: prevRules,
            now: now
        )

        dispatchApprovalDecisions(result.cascadedLiveResponses)
        return result
    }

    public func dismissRetainedApproval(id: String) {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        state.dismissRetainedApproval(id: id)
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices)
    }

    public func clearRetainedApprovals() {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        state.clearRetainedApprovals()
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices)
    }

    public func markUserAway() {
        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelApprovalAutoParkTask()
        isApprovalCardHovered = false
        state.markUserAway()
    }

    @discardableResult
    public func handleUserReturned(now: Date = Date()) -> ReturnResumeOutcome {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let outcome = state.handleUserReturned(now: now)
        pruneApprovalDeadlines()
        syncExpirationSweepTask()
        syncApprovalAutoParkTimer(restartForSameRequest: true)
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices, now: now)

        if outcome != .none {
            onApprovalsResumed?(outcome)
        }
        return outcome
    }

    public func setApprovalCardHovered(_ hovered: Bool) {
        isApprovalCardHovered = hovered
        syncApprovalAutoParkTimer(restartForSameRequest: !hovered)
    }

    public func makePersistedSnapshot(now: Date = Date()) -> PersistedPendingTasksSnapshot {
        state.makePersistedSnapshot(now: now)
    }

    public func restorePersistedSnapshot(
        _ snapshot: PersistedPendingTasksSnapshot,
        now: Date = Date()
    ) {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices
        let prevRules = state.policyEngine.rules

        state.restorePersistedSnapshot(snapshot, now: now)
        persistIfChanged(
            prevQueue: prevQueue,
            prevRetained: prevRetained,
            prevNotices: prevNotices,
            prevRules: prevRules,
            now: now
        )
    }

    public func handleToolActivity(
        _ event: ToolActivityEvent,
        baselineChildPIDs: Set<Int32> = []
    ) {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let wasShowingTarget: Bool
        if event.phase == .finished,
           case .extensionAlert(let active) = state.presentationMode,
           active.id == IslandState.terminalWaitNoticeID(for: event.toolCallID) {
            wasShowingTarget = true
            cancelExtensionAlertTask()
        } else {
            wasShowingTarget = false
        }

        state.handleToolActivity(event, baselineChildPIDs: baselineChildPIDs)
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices)
        if wasShowingTarget {
            isExtensionAlertHovered = false
            syncApprovalAutoParkTimer()
        }
    }

    @discardableResult
    public func detectStalledTools(
        now: Date = Date(),
        nonCommandThreshold: TimeInterval = 1.5,
        commandThreshold: TimeInterval = 1.5,
        agentHasActiveChildProcess: (String) -> Bool = { _ in false }
    ) -> [ExtensionNotice] {
        detectStalledTools(
            now: now,
            nonCommandThreshold: nonCommandThreshold,
            commandThreshold: commandThreshold,
            recordHasNewChildProcess: { record in
                agentHasActiveChildProcess(record.agentID)
            }
        )
    }

    @discardableResult
    public func detectStalledTools(
        now: Date = Date(),
        nonCommandThreshold: TimeInterval = 1.5,
        commandThreshold: TimeInterval = 1.5,
        recordHasNewChildProcess: (InFlightToolRecord) -> Bool
    ) -> [ExtensionNotice] {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let previousAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            previousAlertID = active.id
        } else {
            previousAlertID = nil
        }

        let generated = state.detectStalledTools(
            now: now,
            nonCommandThreshold: nonCommandThreshold,
            commandThreshold: commandThreshold,
            recordHasNewChildProcess: recordHasNewChildProcess
        )

        let currentAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            currentAlertID = active.id
        } else {
            currentAlertID = nil
        }

        if previousAlertID != nil && currentAlertID == nil {
            cancelExtensionAlertTask()
            isExtensionAlertHovered = false
            syncApprovalAutoParkTimer()
        }

        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices, now: now)
        if case .extensionAlert(let presented) = state.presentationMode,
           presented.id != previousAlertID {
            handleNewExtensionAlertPresented(presented)
        }
        return generated
    }

    public func clearSavedApprovalRules() {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices
        let prevRules = state.policyEngine.rules

        state.clearSavedApprovalRules()
        persistIfChanged(
            prevQueue: prevQueue,
            prevRetained: prevRetained,
            prevNotices: prevNotices,
            prevRules: prevRules
        )
    }

    public func finishConfirmation() {
        confirmationTask?.cancel()
        confirmationTask = nil
        state.finishConfirmation()
        syncApprovalAutoParkTimer(restartForSameRequest: true)
    }

    public func pushExtensionNotice(_ notice: ExtensionNotice) {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let didPresent = state.pushExtensionNotice(notice)
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices)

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
        syncApprovalAutoParkTimer()
    }

    public func dismissExtensionNotice(id: String) {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let wasShowingTarget: Bool
        if case .extensionAlert(let active) = state.presentationMode, active.id == id {
            wasShowingTarget = true
            cancelExtensionAlertTask()
        } else {
            wasShowingTarget = false
        }
        state.dismissExtensionNotice(id: id)
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices)
        if wasShowingTarget {
            isExtensionAlertHovered = false
        }
        syncApprovalAutoParkTimer()
    }

    public func clearUnhandledNotices() {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        if case .extensionAlert = state.presentationMode {
            cancelExtensionAlertTask()
            isExtensionAlertHovered = false
        }
        state.clearUnhandledNotices()
        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices)
        syncApprovalAutoParkTimer()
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
        syncApprovalAutoParkTimer(restartForSameRequest: true)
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
        alertPeekTask?.cancel()
        alertPeekTask = nil
        confirmationTask?.cancel()
        confirmationTask = nil
        cancelExtensionAlertTask()
        cancelApprovalAutoParkTask()
        isApprovalCardHovered = false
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
        cancelApprovalAutoParkTask()
        expirationSweepTask?.cancel()
        expirationSweepTask = nil
    }

    private func handleNewExtensionAlertPresented(_ notice: ExtensionNotice) {
        scheduleExtensionAlertAutoDismiss(for: notice.id)
        onExtensionAlertPresented?(notice)
    }

    private func cancelExtensionAlertTask() {
        extensionAlertTask?.cancel()
        extensionAlertTask = nil
    }

    private func cancelApprovalAutoParkTask() {
        approvalAutoParkTask?.cancel()
        approvalAutoParkTask = nil
        approvalAutoParkRequestID = nil
    }

    private func syncApprovalAutoParkTimer(restartForSameRequest: Bool = false) {
        guard case .approval(let active) = state.presentationMode,
              !isApprovalCardHovered,
              let duration = approvalAutoParkDuration else {
            cancelApprovalAutoParkTask()
            return
        }
        if !restartForSameRequest,
           approvalAutoParkRequestID == active.id,
           approvalAutoParkTask != nil {
            return
        }
        cancelApprovalAutoParkTask()
        approvalAutoParkRequestID = active.id
        approvalAutoParkTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            guard let self else { return }
            guard case .approval(let current) = self.state.presentationMode,
                  current.id == active.id,
                  !self.isApprovalCardHovered else {
                return
            }
            self.deferCurrentApproval(markAway: true)
        }
    }

    private func syncExpirationSweepTask() {
        guard let interval = approvalExpirationSweepInterval,
              !approvalWallClockDeadlines.isEmpty,
              !state.approvalQueue.isEmpty else {
            expirationSweepTask?.cancel()
            expirationSweepTask = nil
            return
        }
        guard expirationSweepTask == nil else { return }
        expirationSweepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.sweepWallClockExpiredApprovals()
                if self.approvalWallClockDeadlines.isEmpty || self.state.approvalQueue.isEmpty {
                    self.expirationSweepTask = nil
                    return
                }
            }
        }
    }

    private func sweepWallClockExpiredApprovals() {
        let wallNow = Date()
        let expiredIDs = state.approvalQueue.compactMap { request -> String? in
            guard let deadline = approvalWallClockDeadlines[request.id],
                  wallNow >= deadline else {
                return nil
            }
            return request.id
        }
        for id in expiredIDs {
            _ = retainApproval(id: id, reason: .timedOut, now: wallNow)
        }
    }

    private func pruneApprovalDeadlines() {
        let liveIDs = Set(state.approvalQueue.map(\.id))
        approvalWallClockDeadlines = approvalWallClockDeadlines.filter { liveIDs.contains($0.key) }
    }

    private func persistSnapshot(now: Date = Date()) {
        guard let persistence else { return }
        try? persistence.save(state.makePersistedSnapshot(now: now))
    }

    private func persistIfChanged(
        prevQueue: [ApprovalRequest],
        prevRetained: [RetainedApprovalTask],
        prevNotices: [ExtensionNotice],
        prevRules: [SimilarApprovalRule]? = nil,
        now: Date = Date()
    ) {
        guard persistence != nil else { return }
        let rulesChanged = prevRules.map { $0 != state.policyEngine.rules } ?? false
        if state.approvalQueue != prevQueue
            || state.retainedApprovals != prevRetained
            || state.extensionNotices != prevNotices
            || rulesChanged {
            persistSnapshot(now: now)
        }
    }

    private func scheduleExtensionAlertAutoDismiss(for noticeID: String) {
        cancelExtensionAlertTask()
        guard !isExtensionAlertHovered else {
            return
        }
        if case .extensionAlert(let active) = state.presentationMode,
           active.id == noticeID,
           active.persistUntilDismissed {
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

    private func dispatchApprovalDecisions(_ responses: [ApprovalResponse]) {
        guard !responses.isEmpty, let callback = onApprovalDecision else { return }
        Task {
            for response in responses {
                await callback(response)
            }
        }
    }
}
