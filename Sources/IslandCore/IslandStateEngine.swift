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
    public var currentConversationIDByPID: [Int32: String]
    public var conversationTitleByID: [String: String]
    public var discoveredSubagentsByParentID: [String: [AgentSubagentNode]]
    public var focusedNoticeID: String?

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
        recentlyFinishedToolIDs: [String: Date] = [:],
        currentConversationIDByPID: [Int32: String] = [:],
        conversationTitleByID: [String: String] = [:],
        discoveredSubagentsByParentID: [String: [AgentSubagentNode]] = [:],
        focusedNoticeID: String? = nil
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
        self.currentConversationIDByPID = currentConversationIDByPID
        self.conversationTitleByID = conversationTitleByID
        self.discoveredSubagentsByParentID = discoveredSubagentsByParentID
        self.focusedNoticeID = focusedNoticeID
    }

    public var visibleAgentTree: [AgentTreeNode] {
        var nodes: [AgentTreeNode] = []

        // 1. Non-agy agents remain flat Level-1 roots.
        for agent in allAgents.values where agent.source != .agyCLI && agent.status.isLiveRunning {
            nodes.append(
                AgentTreeNode(
                    id: agent.id,
                    agent: agent,
                    conversations: [],
                    isAgentView: false
                )
            )
        }

        // 2. Partition agyCLI agents into fallback OS processes and deep hook entries.
        let fallbacks = allAgents.values
            .filter { $0.source == .agyCLI && !$0.isDeepIntegrated && $0.status.isLiveRunning }
            .sorted { lhs, rhs in
                let lhsPID = lhs.processIdentifier ?? Int32.max
                let rhsPID = rhs.processIdentifier ?? Int32.max
                if lhsPID != rhsPID {
                    return lhsPID < rhsPID
                }
                return lhs.id < rhs.id
            }

        struct RootBucket {
            let bucketKey: String
            var fallback: AgentInstance?
            var attachedDeep: [AgentInstance] = []
            var attachedSubagents: [AgentInstance] = []

            var knownPID: Int32? {
                if let pid = fallback?.processIdentifier {
                    return pid
                }
                return attachedDeep.first(where: { $0.processIdentifier != nil })?.processIdentifier
            }

            var terminalInfo: TerminalSessionInfo? {
                fallback?.terminalInfo
                    ?? attachedDeep.first(where: { $0.terminalInfo != nil })?.terminalInfo
            }

            var normalizedWorkspacePath: String? {
                IslandState.normalizedWorkspacePath(fallback?.workspacePath)
                    ?? attachedDeep.compactMap { IslandState.normalizedWorkspacePath($0.workspacePath) }.first
            }
        }

        var buckets: [RootBucket] = fallbacks.map {
            RootBucket(bucketKey: $0.id, fallback: $0)
        }
        var bucketIndexByPID: [Int32: Int] = [:]
        var fallbackBucketIndices: [Int] = []
        fallbackBucketIndices.reserveCapacity(buckets.count)
        for (idx, bucket) in buckets.enumerated() {
            fallbackBucketIndices.append(idx)
            if let pid = bucket.fallback?.processIdentifier, bucketIndexByPID[pid] == nil {
                bucketIndexByPID[pid] = idx
            }
        }

        let deepEntries = allAgents.values
            .filter { $0.source == .agyCLI && $0.isDeepIntegrated }
            .sorted { lhs, rhs in
                let lhsPriority = Self.statusUrgency(lhs.status)
                let rhsPriority = Self.statusUrgency(rhs.status)
                if lhsPriority != rhsPriority {
                    return lhsPriority < rhsPriority
                }
                if lhs.lastUpdated != rhs.lastUpdated {
                    return lhs.lastUpdated > rhs.lastUpdated
                }
                return lhs.id < rhs.id
            }

        var deepNonSubagentWithPID: [AgentInstance] = []
        var deepNonSubagentWithoutPID: [AgentInstance] = []
        var liveSubagents: [AgentInstance] = []

        for agent in deepEntries {
            if agent.isSubagent {
                if agent.status.isWorking || agent.status == .waitingApproval {
                    liveSubagents.append(agent)
                }
                continue
            }
            if let pid = agent.processIdentifier {
                let isTrackedCurrent = Self.resolvedConversationID(for: agent)
                    .map { currentConversationIDByPID[pid] == $0 } ?? false
                if agent.status.isLiveRunning || isTrackedCurrent {
                    deepNonSubagentWithPID.append(agent)
                }
            } else if agent.status.isLiveRunning {
                deepNonSubagentWithoutPID.append(agent)
            }
        }

        // Pass 1: Attach PID-bearing deep conversations strictly to their exact PID root.
        for agent in deepNonSubagentWithPID {
            guard let pid = agent.processIdentifier else { continue }
            if let idx = bucketIndexByPID[pid] {
                buckets[idx].attachedDeep.append(agent)
            } else if agent.status.isLiveRunning {
                let newIndex = buckets.count
                buckets.append(
                    RootBucket(
                        bucketKey: "cli:agy:\(pid)",
                        fallback: nil,
                        attachedDeep: [agent]
                    )
                )
                bucketIndexByPID[pid] = newIndex
            }
        }

        // Pass 2: Attach nil-PID deep conversations across staged priority rules.
        func preferredEmptyFallbackIndex(
            for agent: AgentInstance,
            matching predicate: (Int) -> Bool = { _ in true },
            preferAgentViewWhenUnmatchedWorkspace: Bool = false
        ) -> Int? {
            let candidates = fallbackBucketIndices.filter { idx in
                buckets[idx].attachedDeep.isEmpty && predicate(idx)
            }
            guard !candidates.isEmpty else { return nil }
            let wantsWorking = agent.status.isWorking
            if preferAgentViewWhenUnmatchedWorkspace {
                let agentPath = Self.normalizedWorkspacePath(agent.workspacePath)
                let agentMatchesAnyFallback = agentPath.map { path in
                    fallbackBucketIndices.contains { idx in
                        guard let fbPath = Self.normalizedWorkspacePath(buckets[idx].fallback?.workspacePath) else {
                            return false
                        }
                        return Self.pathsAreRelated(path, fbPath)
                    }
                } ?? false
                if !agentMatchesAnyFallback {
                    if let match = candidates.first(where: { idx in
                        (buckets[idx].fallback?.isAgentViewSession ?? false)
                            && Self.isProgramWorking(buckets[idx].terminalInfo) == wantsWorking
                    }) {
                        return match
                    }
                    if let match = candidates.first(where: { idx in
                        buckets[idx].fallback?.isAgentViewSession ?? false
                    }) {
                        return match
                    }
                }
            }
            if let match = candidates.first(where: { idx in
                Self.isProgramWorking(buckets[idx].terminalInfo) == wantsWorking
            }) {
                return match
            }
            if wantsWorking,
               let match = candidates.first(where: { idx in
                   buckets[idx].fallback?.isAgentViewSession ?? false
               }) {
                return match
            }
            return candidates.first
        }

        // Pass 2a: Program Title match (locks shared-server conversations to their exact Zellij pane).
        var unmatchedAfterTitle: [AgentInstance] = []
        for agent in deepNonSubagentWithoutPID {
            if let agentTitle = Self.deepAgentTitleForMatching(
                agent,
                conversationTitleByID: conversationTitleByID
            ) {
                let matchingIndices = buckets.indices.filter { bucketIdx in
                    guard let progTitle = buckets[bucketIdx].terminalInfo?.programTitle else {
                        return false
                    }
                    return Self.titlesMatch(progTitle, agentTitle)
                }
                if !matchingIndices.isEmpty {
                    let wantsWorking = agent.status.isWorking
                    let agentPath = Self.normalizedWorkspacePath(agent.workspacePath)
                    let matchesWS: (Int) -> Bool = { idx in
                        guard let agentPath,
                              let bucketPath = buckets[idx].normalizedWorkspacePath else {
                            return false
                        }
                        return Self.pathsAreRelated(agentPath, bucketPath)
                    }
                    let chosenIdx = matchingIndices.first(where: {
                        buckets[$0].attachedDeep.isEmpty
                            && Self.isProgramWorking(buckets[$0].terminalInfo) == wantsWorking
                    })
                    ?? matchingIndices.first(where: { buckets[$0].attachedDeep.isEmpty })
                    ?? matchingIndices.first(where: matchesWS)
                    ?? matchingIndices[0]
                    buckets[chosenIdx].attachedDeep.append(agent)
                    continue
                }
            }
            unmatchedAfterTitle.append(agent)
        }

        // Pass 2b: Pane match.
        var unmatchedAfterPane: [AgentInstance] = []
        for agent in unmatchedAfterTitle {
            if let agentTerm = agent.terminalInfo,
               TerminalSessionInfo.nonEmpty(agentTerm.paneID) != nil,
               let idx = buckets.indices.first(where: { bucketIdx in
                   guard let candidateTerm = buckets[bucketIdx].terminalInfo else {
                       return false
                   }
                   return agentTerm.matchesPane(of: candidateTerm)
               }) {
                buckets[idx].attachedDeep.append(agent)
            } else {
                unmatchedAfterPane.append(agent)
            }
        }

        // Pass 2c: Exact workspace match.
        var unmatchedAfterExactWS: [AgentInstance] = []
        for agent in unmatchedAfterPane {
            if let agentPath = Self.normalizedWorkspacePath(agent.workspacePath) {
                let exactMatchesPredicate: (Int) -> Bool = { idx in
                    Self.normalizedWorkspacePath(buckets[idx].fallback?.workspacePath) == agentPath
                }
                let emptyExactCandidates = fallbackBucketIndices.filter {
                    buckets[$0].attachedDeep.isEmpty && exactMatchesPredicate($0)
                }
                let allEmptyExplicitlyIdle = !emptyExactCandidates.isEmpty
                    && emptyExactCandidates.allSatisfy { Self.isProgramExplicitlyIdle(buckets[$0].terminalInfo) }
                if agent.status.isWorking,
                   allEmptyExplicitlyIdle,
                   let activeAgentViewIdx = fallbackBucketIndices.first(where: { idx in
                       (buckets[idx].fallback?.isAgentViewSession ?? false)
                           && exactMatchesPredicate(idx)
                           && (Self.isProgramWorking(buckets[idx].terminalInfo) || !buckets[idx].attachedDeep.isEmpty)
                   }) {
                    buckets[activeAgentViewIdx].attachedDeep.append(agent)
                    continue
                }
                if let idx = preferredEmptyFallbackIndex(for: agent, matching: exactMatchesPredicate) {
                    buckets[idx].attachedDeep.append(agent)
                    continue
                }
            }
            unmatchedAfterExactWS.append(agent)
        }

        // Pass 2d: Related workspace match.
        var unmatchedAfterRelatedWS: [AgentInstance] = []
        for agent in unmatchedAfterExactWS {
            if let agentPath = Self.normalizedWorkspacePath(agent.workspacePath),
               let idx = preferredEmptyFallbackIndex(
                   for: agent,
                   matching: { bucketIdx in
                       guard let fallbackPath = Self.normalizedWorkspacePath(buckets[bucketIdx].fallback?.workspacePath) else {
                           return false
                       }
                       return Self.pathsAreRelated(agentPath, fallbackPath)
                   }
               ) {
                buckets[idx].attachedDeep.append(agent)
            } else {
                unmatchedAfterRelatedWS.append(agent)
            }
        }

        // Pass 2e: Remaining unmatched nil-PID deep conversations.
        for agent in unmatchedAfterRelatedWS {
            let emptyCandidates = fallbackBucketIndices.filter { buckets[$0].attachedDeep.isEmpty }
            let allEmptyExplicitlyIdle = !emptyCandidates.isEmpty
                && emptyCandidates.allSatisfy { Self.isProgramExplicitlyIdle(buckets[$0].terminalInfo) }
            if agent.status.isWorking,
               allEmptyExplicitlyIdle,
               let activeAgentViewIdx = fallbackBucketIndices.first(where: { idx in
                   (buckets[idx].fallback?.isAgentViewSession ?? false)
                       && (Self.isProgramWorking(buckets[idx].terminalInfo) || !buckets[idx].attachedDeep.isEmpty)
               }) {
                buckets[activeAgentViewIdx].attachedDeep.append(agent)
            } else if let idx = preferredEmptyFallbackIndex(
                for: agent,
                preferAgentViewWhenUnmatchedWorkspace: true
            ) {
                buckets[idx].attachedDeep.append(agent)
            } else if !fallbackBucketIndices.isEmpty {
                let agentPath = Self.normalizedWorkspacePath(agent.workspacePath)
                let matchesWS: (Int) -> Bool = { idx in
                    guard let agentPath,
                          let fbPath = Self.normalizedWorkspacePath(buckets[idx].fallback?.workspacePath) else {
                        return false
                    }
                    return Self.pathsAreRelated(agentPath, fbPath)
                }
                let agentViewIndices = fallbackBucketIndices.filter {
                    buckets[$0].fallback?.isAgentViewSession ?? false
                }
                if let idx = agentViewIndices.first(where: { matchesWS($0) || Self.isProgramWorking(buckets[$0].terminalInfo) })
                    ?? agentViewIndices.first
                    ?? fallbackBucketIndices.first(where: matchesWS)
                    ?? fallbackBucketIndices.first {
                    buckets[idx].attachedDeep.append(agent)
                }
            } else {
                buckets.append(
                    RootBucket(
                        bucketKey: agent.id,
                        fallback: nil,
                        attachedDeep: [agent]
                    )
                )
            }
        }

        // Pass 3: Attach live Level-3 subagents without creating spurious Level-1 roots.
        for subagent in liveSubagents {
            let parentConvID = TerminalSessionInfo.nonEmpty(subagent.parentConversationID)
            if let parentConvID,
               let idx = buckets.indices.first(where: { bucketIdx in
                   buckets[bucketIdx].attachedDeep.contains {
                       Self.resolvedConversationID(for: $0) == parentConvID
                   }
               }) {
                buckets[idx].attachedSubagents.append(subagent)
                continue
            }
            if let pid = subagent.processIdentifier {
                if let idx = bucketIndexByPID[pid] {
                    buckets[idx].attachedSubagents.append(subagent)
                } else {
                    let newIndex = buckets.count
                    buckets.append(
                        RootBucket(
                            bucketKey: "cli:agy:\(pid)",
                            fallback: nil,
                            attachedSubagents: [subagent]
                        )
                    )
                    bucketIndexByPID[pid] = newIndex
                }
                continue
            }
            if let subTerm = subagent.terminalInfo,
               TerminalSessionInfo.nonEmpty(subTerm.paneID) != nil,
               let idx = buckets.indices.first(where: { bucketIdx in
                   guard let candidateTerm = buckets[bucketIdx].terminalInfo else {
                       return false
                   }
                   return subTerm.matchesPane(of: candidateTerm)
               }) {
                buckets[idx].attachedSubagents.append(subagent)
                continue
            }
            if let subPath = Self.normalizedWorkspacePath(subagent.workspacePath),
               let idx = buckets.indices.first(where: { bucketIdx in
                   guard let bucketPath = buckets[bucketIdx].normalizedWorkspacePath else {
                       return false
                   }
                   return Self.pathsAreRelated(subPath, bucketPath)
               }) {
                buckets[idx].attachedSubagents.append(subagent)
                continue
            }
            let fallbackKey = parentConvID.map { "subparent:\($0)" } ?? subagent.id
            if let idx = buckets.firstIndex(where: { $0.bucketKey == fallbackKey }) {
                buckets[idx].attachedSubagents.append(subagent)
            } else {
                buckets.append(
                    RootBucket(
                        bucketKey: fallbackKey,
                        fallback: nil,
                        attachedSubagents: [subagent]
                    )
                )
            }
        }

        // Lookup any existing agent record by conversationID for placeholder parent titles.
        var anyDeepByConvID: [String: AgentInstance] = [:]
        for agent in deepEntries where !agent.isSubagent {
            if let convID = Self.resolvedConversationID(for: agent), anyDeepByConvID[convID] == nil {
                anyDeepByConvID[convID] = agent
            }
        }

        // Build Level-1 AgentTreeNodes with Level-2 conversations and Level-3 subagents.
        for bucket in buckets {
            guard bucket.fallback != nil || !bucket.attachedDeep.isEmpty || !bucket.attachedSubagents.isEmpty else {
                continue
            }

            // Deduplicate attached Level-2 deep entries by conversationID/id.
            var dedupedDeepByKey: [String: AgentInstance] = [:]
            for agent in bucket.attachedDeep {
                let key = Self.resolvedConversationID(for: agent) ?? agent.id
                if let existing = dedupedDeepByKey[key] {
                    let existingUrgency = Self.statusUrgency(existing.status)
                    let incomingUrgency = Self.statusUrgency(agent.status)
                    if incomingUrgency < existingUrgency
                        || (incomingUrgency == existingUrgency && agent.lastUpdated > existing.lastUpdated) {
                        dedupedDeepByKey[key] = agent
                    }
                } else {
                    dedupedDeepByKey[key] = agent
                }
            }

            // Add placeholder parent entries only when a live subagent references a missing parent.
            var placeholderParentKeys = Set<String>()
            for sub in bucket.attachedSubagents {
                guard let parentConvID = TerminalSessionInfo.nonEmpty(sub.parentConversationID) else {
                    continue
                }
                if dedupedDeepByKey[parentConvID] == nil {
                    if let knownParent = anyDeepByConvID[parentConvID] {
                        dedupedDeepByKey[parentConvID] = knownParent
                    } else {
                        placeholderParentKeys.insert(parentConvID)
                    }
                }
            }

            let rootPID = bucket.knownPID
            let primaryLiveDeep = Self.selectPrimaryLiveDeep(
                from: Array(dedupedDeepByKey.values),
                trackedCurrentConvID: rootPID.flatMap { currentConversationIDByPID[$0] }
            )

            // Non-mutating terminalInfo enrichment for the root row.
            let mergedTerminalInfo = Self.mergeRootTerminalInfo(
                primaryDeep: primaryLiveDeep ?? bucket.attachedDeep.first,
                fallback: bucket.fallback
            )

            // Determine current Level-2 conversation key.
            let trackedCurrentConvID = rootPID.flatMap { currentConversationIDByPID[$0] }
            let hasTrackedCurrent = trackedCurrentConvID.map { dedupedDeepByKey[$0] != nil } ?? false
            let fallbackProgramTitle = TerminalSessionInfo.nonEmpty(bucket.fallback?.terminalInfo?.programTitle)

            let sortedDeepKeys: [String] = dedupedDeepByKey.values.sorted { lhs, rhs in
                if lhs.lastUpdated != rhs.lastUpdated {
                    return lhs.lastUpdated > rhs.lastUpdated
                }
                let lhsUrgency = Self.statusUrgency(lhs.status)
                let rhsUrgency = Self.statusUrgency(rhs.status)
                if lhsUrgency != rhsUrgency {
                    return lhsUrgency < rhsUrgency
                }
                return lhs.id < rhs.id
            }.map { Self.resolvedConversationID(for: $0) ?? $0.id }

            let matchedProgramTitleKey: String? = {
                guard !hasTrackedCurrent, let progTitle = fallbackProgramTitle else {
                    return nil
                }
                return sortedDeepKeys.first { key in
                    guard let entry = dedupedDeepByKey[key],
                          let entryTitle = Self.deepAgentTitleForMatching(
                              entry,
                              conversationTitleByID: conversationTitleByID
                          ) else {
                        return false
                    }
                    return Self.titlesMatch(progTitle, entryTitle)
                }
            }()

            let shouldSynthesizeCurrentFromProgramTitle: Bool = {
                guard !hasTrackedCurrent,
                      matchedProgramTitleKey == nil,
                      let fallback = bucket.fallback,
                      let progTitle = fallbackProgramTitle,
                      !dedupedDeepByKey.isEmpty else {
                    return false
                }
                let fallbackIsWorking = Self.isProgramWorking(fallback.terminalInfo)
                return dedupedDeepByKey.values.contains { entry in
                    guard entry.status.isWorking || entry.status == .waitingApproval else {
                        return false
                    }
                    guard let entryTitle = Self.deepAgentTitleForMatching(
                        entry,
                        conversationTitleByID: conversationTitleByID
                    ) else {
                        return !fallbackIsWorking
                    }
                    return !Self.titlesMatch(entryTitle, progTitle)
                }
            }()

            let currentKey: String? = {
                if shouldSynthesizeCurrentFromProgramTitle {
                    return nil
                }
                if hasTrackedCurrent, let trackedCurrentConvID {
                    return trackedCurrentConvID
                }
                if let matchedProgramTitleKey {
                    return matchedProgramTitleKey
                }
                if let latestKey = sortedDeepKeys.first {
                    return latestKey
                }
                return placeholderParentKeys.sorted().first
            }()

            var conversationNodes: [AgentConversationNode] = []

            if dedupedDeepByKey.isEmpty && placeholderParentKeys.isEmpty {
                // Idle terminal process without active hook events -> resolve official conversation title.
                let fallback = bucket.fallback!
                let rootID = fallback.id
                let folder = Self.folderName(from: fallback.workspacePath)
                let fallbackWS = Self.normalizedWorkspacePath(fallback.workspacePath)
                let isUniqueFallbackWorkspace = fallbackWS.map { ws in
                    fallbacks.filter { Self.normalizedWorkspacePath($0.workspacePath) == ws }.count == 1
                } ?? false

                let trackedTitle: String? = rootPID
                    .flatMap { currentConversationIDByPID[$0] }
                    .flatMap { TerminalSessionInfo.nonEmpty(conversationTitleByID[$0]) }

                let lastOfficialEntryTitle: String? = {
                    let candidates = allAgents.values.filter { entry in
                        guard entry.source == .agyCLI,
                              entry.isDeepIntegrated,
                              !entry.isSubagent,
                              entry.status == .completed || entry.status == .idle,
                              let convID = Self.resolvedConversationID(for: entry),
                              TerminalSessionInfo.nonEmpty(conversationTitleByID[convID]) != nil else {
                            return false
                        }
                        if let rootPID, entry.processIdentifier == rootPID {
                            return true
                        }
                        if entry.processIdentifier == nil,
                           isUniqueFallbackWorkspace,
                           let fallbackWS,
                           let entryWS = Self.normalizedWorkspacePath(entry.workspacePath) {
                            return entryWS == fallbackWS
                        }
                        return false
                    }.sorted { lhs, rhs in
                        let lhsExactPID = (rootPID != nil && lhs.processIdentifier == rootPID)
                        let rhsExactPID = (rootPID != nil && rhs.processIdentifier == rootPID)
                        if lhsExactPID != rhsExactPID {
                            return lhsExactPID
                        }
                        if lhs.lastUpdated != rhs.lastUpdated {
                            return lhs.lastUpdated > rhs.lastUpdated
                        }
                        return lhs.id < rhs.id
                    }
                    guard let best = candidates.first,
                          let convID = Self.resolvedConversationID(for: best) else {
                        return nil
                    }
                    return TerminalSessionInfo.nonEmpty(conversationTitleByID[convID])
                }()

                let title = TerminalSessionInfo.nonEmpty(mergedTerminalInfo?.programTitle)
                    ?? trackedTitle
                    ?? lastOfficialEntryTitle
                    ?? folder
                    ?? "当前终端会话"
                conversationNodes.append(
                    AgentConversationNode(
                        id: "current:\(rootID)",
                        conversationID: nil,
                        title: title,
                        subtitle: nil,
                        status: fallback.status,
                        isCurrent: true,
                        lastUpdated: fallback.lastUpdated,
                        subagents: []
                    )
                )
            } else {
                if shouldSynthesizeCurrentFromProgramTitle,
                   let fallback = bucket.fallback,
                   let progTitle = fallbackProgramTitle {
                    let synthStatus: AgentRunStatus = Self.isProgramWorking(fallback.terminalInfo) ? .running : .active
                    conversationNodes.append(
                        AgentConversationNode(
                            id: "current:\(fallback.id)",
                            conversationID: nil,
                            title: progTitle,
                            subtitle: nil,
                            status: synthStatus,
                            isCurrent: true,
                            lastUpdated: fallback.lastUpdated,
                            subagents: []
                        )
                    )
                }
                for (key, entry) in dedupedDeepByKey {
                    let convID = Self.resolvedConversationID(for: entry)
                    let isCurrent = (key == currentKey)
                    var subagentNodes = Self.collectSubagents(
                        forParentConvID: convID,
                        hookSubagents: bucket.attachedSubagents,
                        discoveredSubagentsByParentID: discoveredSubagentsByParentID,
                        conversationTitleByID: conversationTitleByID
                    )
                    if !entry.status.isWorking && entry.status != .waitingApproval {
                        subagentNodes = subagentNodes.filter { $0.status == .waitingApproval }
                    }
                    guard isCurrent || entry.status.isWorking || entry.status == .waitingApproval || !subagentNodes.isEmpty else {
                        continue
                    }

                    let workspace = entry.workspacePath ?? bucket.fallback?.workspacePath
                    let title = Self.resolveConversationTitle(
                        convID: convID,
                        entryTitle: entry.conversationTitle,
                        programTitle: isCurrent ? mergedTerminalInfo?.programTitle : nil,
                        subtitle: entry.subtitle,
                        workspacePath: workspace,
                        conversationTitleByID: conversationTitleByID
                    )
                    let cleanSubtitle = Self.nonGenericSubtitle(entry.subtitle, workspacePath: workspace)
                    let displaySubtitle = (cleanSubtitle != nil && cleanSubtitle != title) ? cleanSubtitle : nil
                    let displayStatus = Self.conversationDisplayStatus(
                        entryStatus: entry.status,
                        isCurrent: isCurrent,
                        subagents: subagentNodes
                    )
                    conversationNodes.append(
                        AgentConversationNode(
                            id: key,
                            conversationID: convID,
                            title: title,
                            subtitle: displaySubtitle,
                            status: displayStatus,
                            isCurrent: isCurrent,
                            lastUpdated: entry.lastUpdated,
                            subagents: subagentNodes
                        )
                    )
                }

                for parentConvID in placeholderParentKeys.sorted() {
                    let isCurrent = (parentConvID == currentKey)
                    let subagentNodes = Self.collectSubagents(
                        forParentConvID: parentConvID,
                        hookSubagents: bucket.attachedSubagents,
                        discoveredSubagentsByParentID: discoveredSubagentsByParentID,
                        conversationTitleByID: conversationTitleByID
                    )
                    guard isCurrent || !subagentNodes.isEmpty else { continue }
                    let latestDate = subagentNodes.map(\.lastUpdated).max() ?? Date.distantPast
                    let title = TerminalSessionInfo.nonEmpty(conversationTitleByID[parentConvID])
                        ?? Self.shortConversationID(parentConvID)
                    let displayStatus = Self.rollupStatus(
                        statuses: subagentNodes.map(\.status),
                        fallback: .active
                    )
                    conversationNodes.append(
                        AgentConversationNode(
                            id: parentConvID,
                            conversationID: parentConvID,
                            title: title,
                            subtitle: nil,
                            status: displayStatus,
                            isCurrent: isCurrent,
                            lastUpdated: latestDate,
                            subagents: subagentNodes
                        )
                    )
                }

                conversationNodes.sort { lhs, rhs in
                    if lhs.isCurrent != rhs.isCurrent {
                        return lhs.isCurrent
                    }
                    let lhsUrgency = Self.statusUrgency(lhs.status)
                    let rhsUrgency = Self.statusUrgency(rhs.status)
                    if lhsUrgency != rhsUrgency {
                        return lhsUrgency < rhsUrgency
                    }
                    if lhs.lastUpdated != rhs.lastUpdated {
                        return lhs.lastUpdated > rhs.lastUpdated
                    }
                    return lhs.id < rhs.id
                }
            }

            // Roll up Level-1 status from Level-2 conversations and Level-3 subagents.
            var allStatuses: [AgentRunStatus] = []
            for conv in conversationNodes {
                allStatuses.append(conv.status)
                for sub in conv.subagents {
                    allStatuses.append(sub.status)
                }
            }
            let rollupFallback: AgentRunStatus = (dedupedDeepByKey.isEmpty && placeholderParentKeys.isEmpty)
                ? (bucket.fallback?.status ?? .active)
                : .active
            let aggregatedStatus = Self.rollupStatus(statuses: allStatuses, fallback: rollupFallback)
            let isAgentView = (bucket.fallback?.isAgentViewSession ?? false)
                || bucket.attachedDeep.contains(where: \.isAgentViewSession)

            var displayAgent: AgentInstance
            if let primaryLiveDeep {
                displayAgent = primaryLiveDeep
            } else if let fallback = bucket.fallback {
                displayAgent = fallback
            } else if let firstDeep = bucket.attachedDeep.first {
                displayAgent = firstDeep
            } else {
                let seed = bucket.attachedSubagents[0]
                displayAgent = AgentInstance(
                    id: bucket.bucketKey,
                    name: seed.name,
                    company: seed.company,
                    source: .agyCLI,
                    status: aggregatedStatus,
                    subtitle: aggregatedStatus.localizedLabel,
                    workspacePath: seed.workspacePath,
                    processIdentifier: seed.processIdentifier,
                    bundleIdentifier: seed.bundleIdentifier,
                    terminalInfo: mergedTerminalInfo,
                    lastUpdated: seed.lastUpdated,
                    isDeepIntegrated: true,
                    quickActionLabel: seed.quickActionLabel
                )
            }

            displayAgent.status = aggregatedStatus
            displayAgent.terminalInfo = mergedTerminalInfo
            displayAgent.isAgentViewSession = isAgentView
            if let fallback = bucket.fallback {
                displayAgent.isDeepIntegrated = !bucket.attachedDeep.isEmpty || fallback.isDeepIntegrated
                if displayAgent.processIdentifier == nil {
                    displayAgent.processIdentifier = fallback.processIdentifier
                }
                if TerminalSessionInfo.nonEmpty(displayAgent.workspacePath) == nil {
                    displayAgent.workspacePath = fallback.workspacePath
                }
            } else {
                displayAgent.isDeepIntegrated = true
            }

            if displayAgent.source == .agyCLI,
               !aggregatedStatus.isWorking,
               aggregatedStatus != .waitingApproval,
               let fallbackSubtitle = TerminalSessionInfo.nonEmpty(bucket.fallback?.subtitle),
               Self.nonGenericSubtitle(displayAgent.subtitle, workspacePath: displayAgent.workspacePath) == nil {
                displayAgent.subtitle = fallbackSubtitle
            }

            let rootID = bucket.fallback?.id ?? bucket.bucketKey
            // Keep displayAgent.id pointing at the primary live deep session when present
            // so visibleRunningAgents remains compatible with existing callers and tests,
            // while AgentTreeNode.id stays anchored to the stable fallback PID root ID.
            displayAgent.id = primaryLiveDeep?.id ?? bucket.fallback?.id ?? bucket.bucketKey

            nodes.append(
                AgentTreeNode(
                    id: rootID,
                    agent: displayAgent,
                    conversations: conversationNodes,
                    isAgentView: isAgentView
                )
            )
        }

        return nodes.sorted { lhs, rhs in
            if lhs.agent.isDeepIntegrated != rhs.agent.isDeepIntegrated {
                return lhs.agent.isDeepIntegrated
            }
            if lhs.agent.company.sortPriority != rhs.agent.company.sortPriority {
                return lhs.agent.company.sortPriority < rhs.agent.company.sortPriority
            }
            let nameOrder = lhs.agent.name.localizedCaseInsensitiveCompare(rhs.agent.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            if lhs.agent.id != rhs.agent.id {
                return lhs.agent.id < rhs.agent.id
            }
            return lhs.id < rhs.id
        }
    }

    public var visibleRunningAgents: [AgentInstance] {
        visibleAgentTree.map(\.agent)
    }

    public var preferredExpandedHeight: CGFloat {
        guard selectedTab == .running else {
            return 264
        }
        let tree = visibleAgentTree
        var estimate: CGFloat = 78
        var agyRootsWithConversations = 0

        for node in tree {
            estimate += 48
            if !node.conversations.isEmpty {
                if node.agent.source == .agyCLI {
                    agyRootsWithConversations += 1
                }
                estimate += 10
                for conv in node.conversations {
                    estimate += 26
                    estimate += CGFloat(min(conv.subagents.count, 4)) * 22
                }
            }
        }
        if tree.count > 1 {
            estimate += CGFloat(tree.count - 1) * 7
        }
        if agyRootsWithConversations >= 2 {
            estimate = max(estimate, 304)
        }
        return max(264, min(386, estimate))
    }

    private static func resolvedConversationID(for agent: AgentInstance) -> String? {
        if let convID = TerminalSessionInfo.nonEmpty(agent.conversationID) {
            return convID
        }
        if agent.id.hasPrefix("agy:") {
            return TerminalSessionInfo.nonEmpty(String(agent.id.dropFirst("agy:".count)))
        }
        return nil
    }

    private static func statusUrgency(_ status: AgentRunStatus) -> Int {
        switch status {
        case .waitingApproval:
            return 0
        case .running:
            return 1
        case .thinking:
            return 2
        case .active:
            return 3
        case .completed:
            return 4
        case .idle:
            return 5
        case .error:
            return 6
        }
    }

    private static func rollupStatus(statuses: [AgentRunStatus], fallback: AgentRunStatus) -> AgentRunStatus {
        if statuses.contains(.waitingApproval) {
            return .waitingApproval
        }
        if statuses.contains(.running) {
            return .running
        }
        if statuses.contains(.thinking) {
            return .thinking
        }
        return fallback
    }

    private static func conversationDisplayStatus(
        entryStatus: AgentRunStatus,
        isCurrent: Bool,
        subagents: [AgentSubagentNode]
    ) -> AgentRunStatus {
        let subStatuses = subagents.map(\.status)
        if subStatuses.contains(.waitingApproval) || entryStatus == .waitingApproval {
            return .waitingApproval
        }
        if entryStatus == .running || subStatuses.contains(.running) {
            return .running
        }
        if entryStatus == .thinking || subStatuses.contains(.thinking) {
            return .thinking
        }
        if isCurrent && (entryStatus == .completed || entryStatus == .idle || entryStatus == .error) {
            return .active
        }
        return entryStatus
    }

    private static func selectPrimaryLiveDeep(
        from entries: [AgentInstance],
        trackedCurrentConvID: String?
    ) -> AgentInstance? {
        let liveEntries = entries.filter { $0.status.isLiveRunning }
        guard !liveEntries.isEmpty else { return nil }
        if let trackedCurrentConvID,
           let matched = liveEntries.first(where: { resolvedConversationID(for: $0) == trackedCurrentConvID }) {
            return matched
        }
        return liveEntries.sorted { lhs, rhs in
            let lhsUrgency = statusUrgency(lhs.status)
            let rhsUrgency = statusUrgency(rhs.status)
            if lhsUrgency != rhsUrgency {
                return lhsUrgency < rhsUrgency
            }
            if lhs.lastUpdated != rhs.lastUpdated {
                return lhs.lastUpdated > rhs.lastUpdated
            }
            return lhs.id < rhs.id
        }.first
    }

    private static func mergeRootTerminalInfo(
        primaryDeep: AgentInstance?,
        fallback: AgentInstance?
    ) -> TerminalSessionInfo? {
        guard let fallbackTerm = fallback?.terminalInfo else {
            return primaryDeep?.terminalInfo
        }
        guard let deepTerm = primaryDeep?.terminalInfo else {
            return fallbackTerm
        }
        if let deepPID = primaryDeep?.processIdentifier,
           let fbPID = fallback?.processIdentifier,
           deepPID == fbPID {
            return deepTerm.enriched(with: fallbackTerm)
        }
        if deepTerm.matchesPane(of: fallbackTerm) {
            return deepTerm.enriched(with: fallbackTerm)
        }
        if TerminalSessionInfo.nonEmpty(deepTerm.paneTitle) == nil {
            return deepTerm.enriched(with: fallbackTerm)
        }
        var updated = deepTerm
        if TerminalSessionInfo.nonEmpty(updated.programTitle) == nil {
            updated.programTitle = TerminalSessionInfo.nonEmpty(fallbackTerm.programTitle)
        }
        if TerminalSessionInfo.nonEmpty(updated.programState) == nil {
            updated.programState = TerminalSessionInfo.nonEmpty(fallbackTerm.programState)
        }
        return updated
    }

    private static func collectSubagents(
        forParentConvID parentConvID: String?,
        hookSubagents: [AgentInstance],
        discoveredSubagentsByParentID: [String: [AgentSubagentNode]],
        conversationTitleByID: [String: String]
    ) -> [AgentSubagentNode] {
        guard let parentConvID = TerminalSessionInfo.nonEmpty(parentConvID) else {
            return []
        }

        var mergedByConvID: [String: AgentSubagentNode] = [:]

        func mergeNode(_ incoming: AgentSubagentNode) {
            guard incoming.status.isWorking || incoming.status == .waitingApproval else {
                return
            }
            let key = incoming.conversationID
            if let existing = mergedByConvID[key] {
                let incomingUrgency = statusUrgency(incoming.status)
                let existingUrgency = statusUrgency(existing.status)
                let bestStatus = incomingUrgency < existingUrgency ? incoming.status : existing.status
                let bestDate = max(existing.lastUpdated, incoming.lastUpdated)
                let incomingTitle = TerminalSessionInfo.nonEmpty(incoming.title)
                let existingTitle = TerminalSessionInfo.nonEmpty(existing.title)
                let shortID = shortConversationID(key)
                let bestTitle: String
                if let stored = TerminalSessionInfo.nonEmpty(conversationTitleByID[key]) {
                    bestTitle = stored
                } else if let incomingTitle, incomingTitle != key, incomingTitle != shortID {
                    if let existingTitle, existingTitle != key, existingTitle != shortID, existing.lastUpdated > incoming.lastUpdated {
                        bestTitle = existingTitle
                    } else {
                        bestTitle = incomingTitle
                    }
                } else if let existingTitle, !existingTitle.isEmpty {
                    bestTitle = existingTitle
                } else {
                    bestTitle = incomingTitle ?? shortID
                }
                mergedByConvID[key] = AgentSubagentNode(
                    id: existing.id,
                    conversationID: key,
                    parentConversationID: parentConvID,
                    title: bestTitle,
                    status: bestStatus,
                    lastUpdated: bestDate
                )
            } else {
                var normalized = incoming
                normalized.parentConversationID = parentConvID
                if let stored = TerminalSessionInfo.nonEmpty(conversationTitleByID[key]) {
                    normalized.title = stored
                }
                mergedByConvID[key] = normalized
            }
        }

        if let discovered = discoveredSubagentsByParentID[parentConvID] {
            for node in discovered {
                mergeNode(node)
            }
        }

        for agent in hookSubagents {
            guard TerminalSessionInfo.nonEmpty(agent.parentConversationID) == parentConvID,
                  let subConvID = resolvedConversationID(for: agent) else {
                continue
            }
            let title = TerminalSessionInfo.nonEmpty(conversationTitleByID[subConvID])
                ?? TerminalSessionInfo.nonEmpty(agent.conversationTitle)
                ?? nonGenericSubtitle(agent.subtitle, workspacePath: agent.workspacePath)
                ?? shortConversationID(subConvID)
            mergeNode(
                AgentSubagentNode(
                    id: agent.id,
                    conversationID: subConvID,
                    parentConversationID: parentConvID,
                    title: title,
                    status: agent.status,
                    lastUpdated: agent.lastUpdated
                )
            )
        }

        return mergedByConvID.values.sorted { lhs, rhs in
            if lhs.lastUpdated != rhs.lastUpdated {
                return lhs.lastUpdated > rhs.lastUpdated
            }
            return lhs.id < rhs.id
        }
    }

    private static func isProgramWorking(_ terminalInfo: TerminalSessionInfo?) -> Bool {
        terminalInfo?.programState?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "working"
    }

    private static func isProgramExplicitlyIdle(_ terminalInfo: TerminalSessionInfo?) -> Bool {
        terminalInfo?.programState?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "idle"
    }

    private static func normalizedTitleForMatching(_ raw: String?) -> String? {
        guard let trimmed = TerminalSessionInfo.nonEmpty(raw) else { return nil }
        return trimmed.lowercased()
    }

    private static func titlesMatch(_ rawLHS: String, _ rawRHS: String) -> Bool {
        guard let lhs = normalizedTitleForMatching(rawLHS),
              let rhs = normalizedTitleForMatching(rawRHS) else {
            return false
        }
        if lhs == rhs {
            return true
        }
        if lhs.count >= 8 && rhs.hasPrefix(lhs) {
            return true
        }
        if rhs.count >= 8 && lhs.hasPrefix(rhs) {
            return true
        }
        return false
    }

    private static func deepAgentTitleForMatching(
        _ agent: AgentInstance,
        conversationTitleByID: [String: String]
    ) -> String? {
        if let convID = resolvedConversationID(for: agent),
           let stored = normalizedTitleForMatching(conversationTitleByID[convID]) {
            return stored
        }
        if let direct = normalizedTitleForMatching(agent.conversationTitle) {
            return direct
        }
        if let sub = normalizedTitleForMatching(nonGenericSubtitle(agent.subtitle, workspacePath: agent.workspacePath)) {
            return sub
        }
        return nil
    }

    private static func resolveConversationTitle(
        convID: String?,
        entryTitle: String?,
        programTitle: String?,
        subtitle: String?,
        workspacePath: String?,
        conversationTitleByID: [String: String]
    ) -> String {
        if let convID, let stored = TerminalSessionInfo.nonEmpty(conversationTitleByID[convID]) {
            return stored
        }
        if let prog = TerminalSessionInfo.nonEmpty(programTitle) {
            return prog
        }
        if let title = TerminalSessionInfo.nonEmpty(entryTitle) {
            return title
        }
        if let specificSub = nonGenericSubtitle(subtitle, workspacePath: workspacePath) {
            return specificSub
        }
        if let convID {
            return shortConversationID(convID)
        }
        return folderName(from: workspacePath) ?? "当前终端会话"
    }

    private static func nonGenericSubtitle(_ raw: String?, workspacePath: String?) -> String? {
        guard let trimmed = TerminalSessionInfo.nonEmpty(raw) else { return nil }
        let genericTokens: Set<String> = [
            "running", "thinking", "working", "active", "idle", "completed", "error",
            "sessionstart", "preinvocation", "postinvocation", "pretooluse", "posttooluse", "stop",
            "no_tool_call", "会话已结束", "会话已启动", "已中断",
            "终端会话", "运行中", "思考中", "等待审批", "活跃", "空闲", "已完成", "异常",
            "正在思考", "正在运行"
        ]
        let folder = folderName(from: workspacePath)
        var candidate = trimmed
        if let folder, candidate == folder {
            return nil
        }
        if let folder, candidate.hasPrefix("\(folder) · ") {
            candidate = String(candidate.dropFirst("\(folder) · ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !candidate.isEmpty else { return nil }
        if genericTokens.contains(candidate.lowercased()) {
            return nil
        }
        return trimmed
    }

    private static func shortConversationID(_ convID: String) -> String {
        let trimmed = convID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 8 {
            return trimmed
        }
        return String(trimmed.prefix(8))
    }

    private static func folderName(from workspacePath: String?) -> String? {
        guard let normalized = normalizedWorkspacePath(workspacePath) else { return nil }
        let last = URL(fileURLWithPath: normalized).lastPathComponent
        return (last.isEmpty || last == "/") ? nil : last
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

    public var hasUnhandledReminders: Bool {
        !extensionNotices.isEmpty
    }

    public var centerReminderNotice: ExtensionNotice? {
        guard let first = extensionNotices.first else {
            return nil
        }
        var best = first
        var bestRank = Self.noticePriorityRank(first.priority)
        for notice in extensionNotices.dropFirst() {
            let rank = Self.noticePriorityRank(notice.priority)
            if rank > bestRank {
                best = notice
                bestRank = rank
            } else if rank == bestRank && notice.createdAt > best.createdAt {
                best = notice
            }
        }
        return best
    }

    private static func noticePriorityRank(_ priority: NoticePriority) -> Int {
        switch priority {
        case .urgent:
            return 2
        case .high:
            return 1
        case .normal:
            return 0
        }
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

    public static func paneWaitNoticeID(for paneID: String) -> String {
        "terminal-wait:pane:\(paneID)"
    }

    public static func transcriptWaitNoticeID(for agentID: String) -> String {
        "terminal-wait:transcript:\(agentID)"
    }

    public func resolvedAgentForFocus(_ agent: AgentInstance) -> AgentInstance {
        if TerminalSessionInfo.nonEmpty(agent.terminalInfo?.paneID) != nil {
            return agent
        }
        guard let bucketTerm = resolvedBucket(for: agent)?.agent.terminalInfo else {
            return agent
        }
        var enriched = agent
        enriched.terminalInfo = agent.terminalInfo?.enriched(with: bucketTerm) ?? bucketTerm
        return enriched
    }

    public func resolvedAgentForFocus(agentID: String) -> AgentInstance? {
        guard let agent = allAgents[agentID] else {
            return nil
        }
        return resolvedAgentForFocus(agent)
    }

    private func resolvedBucket(for agentID: String) -> AgentTreeNode? {
        if let agent = allAgents[agentID] {
            return resolvedBucket(for: agent)
        }
        return visibleAgentTree.first { node in
            node.id == agentID
                || node.agent.id == agentID
                || node.conversations.contains { conv in
                    conv.id == agentID
                        || (conv.conversationID.map { "agy:\($0)" == agentID } ?? false)
                        || conv.subagents.contains { $0.id == agentID }
                }
        }
    }

    private func resolvedBucket(for agent: AgentInstance) -> AgentTreeNode? {
        let convID = Self.resolvedConversationID(for: agent)
        return visibleAgentTree.first { node in
            if node.id == agent.id || node.agent.id == agent.id {
                return true
            }
            return node.conversations.contains { conv in
                if conv.id == agent.id {
                    return true
                }
                if let convID, conv.conversationID == convID {
                    return true
                }
                return conv.subagents.contains { sub in
                    sub.id == agent.id || (convID != nil && sub.conversationID == convID)
                }
            }
        }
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
            if TerminalSessionInfo.nonEmpty(merged.conversationID) == nil {
                merged.conversationID = previous.conversationID
            }
            if TerminalSessionInfo.nonEmpty(merged.parentConversationID) == nil {
                merged.parentConversationID = previous.parentConversationID
            }
            if TerminalSessionInfo.nonEmpty(merged.conversationTitle) == nil {
                merged.conversationTitle = previous.conversationTitle
            }
            if !merged.isAgentViewSession && previous.isAgentViewSession {
                merged.isAgentViewSession = true
            }
        }
        let isTransitionToStopped = merged.status == .completed || merged.status == .error || merged.status == .idle
        let preTransitionBucket = isTransitionToStopped ? resolvedBucket(for: merged.id) : nil
        allAgents[merged.id] = merged

        let resolvedConvID = Self.resolvedConversationID(for: merged)
        if merged.source == .agyCLI && merged.isDeepIntegrated && !merged.isSubagent {
            if let pid = merged.processIdentifier,
               let convID = resolvedConvID,
               agent.status == .active || agent.status == .thinking {
                currentConversationIDByPID[pid] = convID
                let siblingIDs = allAgents.compactMap { key, other -> String? in
                    guard key != merged.id,
                          other.source == .agyCLI,
                          other.isDeepIntegrated,
                          !other.isSubagent,
                          other.processIdentifier == pid,
                          other.status == .active else {
                        return nil
                    }
                    return key
                }
                for siblingID in siblingIDs {
                    allAgents[siblingID]?.status = .idle
                }
            }
        }

        if isTransitionToStopped {
            clearInFlightTools(forAgentID: merged.id, fallbackBucket: preTransitionBucket)
            cleanupHierarchyOnStop(for: merged, resolvedConvID: resolvedConvID)
            if merged.isSubagent {
                return
            }
        }

        if merged.isSubagent {
            return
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
        guard let removed = allAgents[id] else { return }
        clearInFlightTools(forAgentID: id)
        allAgents.removeValue(forKey: id)
        if let convID = Self.resolvedConversationID(for: removed) {
            discoveredSubagentsByParentID.removeValue(forKey: convID)
        }
    }

    public mutating func updateConversationMetadata(
        conversationID: String,
        title: String?,
        parentConversationID: String?
    ) {
        guard let cleanConvID = TerminalSessionInfo.nonEmpty(conversationID) else {
            return
        }
        let cleanTitle = TerminalSessionInfo.nonEmpty(title)
        let cleanParent = TerminalSessionInfo.nonEmpty(parentConversationID)

        if let cleanTitle {
            conversationTitleByID[cleanConvID] = cleanTitle
        }

        let matchingKeys = allAgents.compactMap { key, agent -> String? in
            guard agent.source == .agyCLI,
                  agent.isDeepIntegrated,
                  Self.resolvedConversationID(for: agent) == cleanConvID else {
                return nil
            }
            return key
        }
        for key in matchingKeys {
            guard var agent = allAgents[key] else { continue }
            var changed = false
            if let cleanTitle, agent.conversationTitle != cleanTitle {
                agent.conversationTitle = cleanTitle
                changed = true
            }
            if let cleanParent, cleanParent != cleanConvID, agent.parentConversationID != cleanParent {
                agent.parentConversationID = cleanParent
                changed = true
            }
            if changed {
                allAgents[key] = agent
            }
        }

        if let cleanTitle {
            for parentKey in Array(discoveredSubagentsByParentID.keys) {
                guard var nodes = discoveredSubagentsByParentID[parentKey] else { continue }
                var changed = false
                for idx in nodes.indices where nodes[idx].conversationID == cleanConvID {
                    if nodes[idx].title != cleanTitle {
                        nodes[idx].title = cleanTitle
                        changed = true
                    }
                }
                if changed {
                    discoveredSubagentsByParentID[parentKey] = nodes
                }
            }
        }
    }

    public mutating func syncDiscoveredSubagents(
        parentConversationID: String,
        subagents: [AgentSubagentNode]
    ) {
        guard let cleanParent = TerminalSessionInfo.nonEmpty(parentConversationID) else {
            return
        }
        let active = subagents.filter { $0.status.isWorking || $0.status == .waitingApproval }
        if active.isEmpty {
            discoveredSubagentsByParentID.removeValue(forKey: cleanParent)
        } else {
            discoveredSubagentsByParentID[cleanParent] = active
        }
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
        cleanupHierarchyOnStop(for: agent, resolvedConvID: Self.resolvedConversationID(for: agent))
        return true
    }

    private mutating func cleanupHierarchyOnStop(for agent: AgentInstance, resolvedConvID: String?) {
        if agent.isSubagent {
            if let parentID = TerminalSessionInfo.nonEmpty(agent.parentConversationID),
               let subConvID = resolvedConvID,
               var list = discoveredSubagentsByParentID[parentID] {
                list.removeAll { $0.conversationID == subConvID }
                if list.isEmpty {
                    discoveredSubagentsByParentID.removeValue(forKey: parentID)
                } else {
                    discoveredSubagentsByParentID[parentID] = list
                }
            }
            return
        }
        guard let convID = resolvedConvID else { return }
        discoveredSubagentsByParentID.removeValue(forKey: convID)
        let childIDs = allAgents.compactMap { key, other -> String? in
            guard other.isSubagent,
                  TerminalSessionInfo.nonEmpty(other.parentConversationID) == convID,
                  other.status.isLiveRunning,
                  other.status != .waitingApproval else {
                return nil
            }
            return key
        }
        for childID in childIDs {
            allAgents[childID]?.status = .idle
            clearInFlightTools(forAgentID: childID)
        }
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
        var pidClaimedFallbackIndices = Set<Int>()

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

        // Priority 1: Exact processIdentifier match. Do NOT consume the fallback index so
        // multiple conversations/subagents sharing the same PID are all enriched.
        for deepID in deepIDs {
            guard let pid = allAgents[deepID]?.processIdentifier else { continue }
            if let fallbackIndex = fallbackAgents.indices.first(where: {
                fallbackAgents[$0].processIdentifier == pid
            }) {
                pidClaimedFallbackIndices.insert(fallbackIndex)
                applyEnrichment(deepID: deepID, from: fallbackAgents[fallbackIndex])
            }
        }

        // Priority 2: Matching non-empty (multiplexer, multiplexerSession, paneID).
        // Only runs for deep entries without a known PID so a PID-bearing entry never steals
        // another process's terminalInfo.
        for deepID in deepIDs where !matchedDeepIDs.contains(deepID) {
            guard allAgents[deepID]?.processIdentifier == nil,
                  let deepTerm = allAgents[deepID]?.terminalInfo,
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

        // Priority 3: Unique standardized workspacePath match across remaining unmatched
        // nil-PID deep rows and unclaimed fallback rows.
        var unmatchedDeepByPath: [String: [String]] = [:]
        for deepID in deepIDs where !matchedDeepIDs.contains(deepID) {
            guard allAgents[deepID]?.processIdentifier == nil else { continue }
            if let path = Self.normalizedWorkspacePath(allAgents[deepID]?.workspacePath) {
                unmatchedDeepByPath[path, default: []].append(deepID)
            }
        }

        var unmatchedFallbackByPath: [String: [Int]] = [:]
        for idx in fallbackAgents.indices
        where !matchedFallbackIndices.contains(idx) && !pidClaimedFallbackIndices.contains(idx) {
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
        graceInterval: TimeInterval = 5.0,
        isProcessAlive: (Int32) -> Bool = { _ in false }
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
                    if now.timeIntervalSince(agent.lastUpdated) < graceInterval && isProcessAlive(pid) {
                        return nil
                    }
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
            let removed = allAgents.removeValue(forKey: id)
            clearInFlightTools(forAgentID: id)
            if let convID = removed.flatMap(Self.resolvedConversationID) {
                discoveredSubagentsByParentID.removeValue(forKey: convID)
            }
        }

        let remainingDeepPIDs = Set(
            allAgents.values
                .filter { $0.source == .agyCLI && $0.isDeepIntegrated && $0.status.isLiveRunning }
                .compactMap(\.processIdentifier)
        )
        for pid in Array(currentConversationIDByPID.keys) {
            if !liveFallbackPIDs.contains(pid) && !remainingDeepPIDs.contains(pid) && !isProcessAlive(pid) {
                currentConversationIDByPID.removeValue(forKey: pid)
            }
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

    public mutating func openUnhandledNotice(id: String? = nil) {
        switch presentationMode {
        case .approval, .confirmation:
            return
        case .collapsed, .alertPeek, .expanded, .extensionAlert:
            break
        }
        selectedTab = .unhandled
        focusedNoticeID = id ?? (extensionNotices.count == 1 ? extensionNotices.first?.id : nil)
        presentationMode = .expanded(.unhandled)
    }

    public mutating func clearFocusedNotice() {
        focusedNoticeID = nil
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
            if ApprovalRiskClassifier.isNonInteractiveSafeTool(event.toolName) {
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
            dismissExtensionNotice(id: Self.transcriptWaitNoticeID(for: event.agentID))
            let hasOtherInFlightTool = inFlightTools.values.contains { $0.agentID == event.agentID }
            if !hasOtherInFlightTool {
                dismissPaneWaitNoticeIfOwned(by: event.agentID)
            }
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
            guard record.mayRequireApproval,
                  ApprovalRiskClassifier.isInteractiveUserPromptTool(record.toolName) else {
                continue
            }
            if liveApprovalIDs.contains(record.toolCallID) || record.hasNotifiedStall {
                continue
            }
            guard now.timeIntervalSince(record.startedAt) >= nonCommandThreshold else {
                continue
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

    @discardableResult
    public mutating func handleTerminalPaneState(
        paneID: String,
        multiplexer: String = "Tern",
        state rawState: String,
        outcome: String? = nil,
        detailOverride: String? = nil,
        now: Date = Date()
    ) -> ExtensionNotice? {
        guard let cleanPaneID = TerminalSessionInfo.nonEmpty(paneID) else {
            return nil
        }
        let normalizedState = rawState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedMux = TerminalSessionInfo.nonEmpty(multiplexer)?.lowercased()

        func matchesPane(_ info: TerminalSessionInfo?) -> Bool {
            guard let info,
                  let candidatePane = TerminalSessionInfo.nonEmpty(info.paneID),
                  candidatePane == cleanPaneID else {
                return false
            }
            if let normalizedMux {
                if let candidateMux = TerminalSessionInfo.nonEmpty(info.multiplexer)?.lowercased() {
                    return candidateMux == normalizedMux
                }
                return TerminalSessionInfo.nonEmpty(info.terminalApp)?.lowercased() == normalizedMux
            }
            return true
        }

        var matchedAgentIDs = Set<String>()
        var matchingProgramTitles: [String] = []
        for (id, agent) in allAgents where agent.status.isLiveRunning && matchesPane(agent.terminalInfo) {
            matchedAgentIDs.insert(id)
            if let title = TerminalSessionInfo.nonEmpty(agent.terminalInfo?.programTitle) {
                matchingProgramTitles.append(title)
            }
        }

        var matchingConvIDs = Set<String>()
        for node in visibleAgentTree where matchesPane(node.agent.terminalInfo) {
            if let title = TerminalSessionInfo.nonEmpty(node.agent.terminalInfo?.programTitle) {
                matchingProgramTitles.append(title)
            }
            if allAgents[node.id]?.status.isLiveRunning == true {
                matchedAgentIDs.insert(node.id)
            }
            if allAgents[node.agent.id]?.status.isLiveRunning == true {
                matchedAgentIDs.insert(node.agent.id)
            }
            for conv in node.conversations {
                if let convID = TerminalSessionInfo.nonEmpty(conv.conversationID) {
                    matchingConvIDs.insert(convID)
                }
                if allAgents[conv.id]?.status.isLiveRunning == true {
                    matchedAgentIDs.insert(conv.id)
                }
                for sub in conv.subagents {
                    if let subConvID = TerminalSessionInfo.nonEmpty(sub.conversationID) {
                        matchingConvIDs.insert(subConvID)
                    }
                    if allAgents[sub.id]?.status.isLiveRunning == true {
                        matchedAgentIDs.insert(sub.id)
                    }
                }
            }
        }
        if !matchingConvIDs.isEmpty {
            for (id, agent) in allAgents where agent.status.isLiveRunning && agent.isDeepIntegrated {
                if let convID = Self.resolvedConversationID(for: agent),
                   matchingConvIDs.contains(convID) {
                    matchedAgentIDs.insert(id)
                }
            }
        }

        // ZERO-FP GUARD: Never emit notices for non-AI panes (e.g. nvim, notebook.panel, plain shell).
        guard !matchedAgentIDs.isEmpty else {
            dismissExtensionNotice(id: Self.paneWaitNoticeID(for: cleanPaneID))
            return nil
        }

        let mappedProgramState: String?
        switch normalizedState {
        case "waiting_input", "blocked":
            mappedProgramState = "waiting_input"
        case "working":
            mappedProgramState = "working"
        case "idle", "done", "error", "exited", "closed":
            mappedProgramState = "idle"
        default:
            mappedProgramState = nil
        }

        if let mappedProgramState {
            for id in matchedAgentIDs {
                if allAgents[id]?.terminalInfo != nil {
                    allAgents[id]?.terminalInfo?.programState = mappedProgramState
                }
            }
        }

        switch normalizedState {
        case "waiting_input", "blocked":
            let activeToolAgentIDs = Set(
                inFlightTools.values
                    .filter { matchedAgentIDs.contains($0.agentID) }
                    .map(\.agentID)
            )
            let matchedAgents = matchedAgentIDs.compactMap { allAgents[$0] }
            let sortedCandidates = matchedAgents.sorted { lhs, rhs in
                let lhsRank = Self.paneAgentSelectionRank(lhs, hasInFlightTool: activeToolAgentIDs.contains(lhs.id))
                let rhsRank = Self.paneAgentSelectionRank(rhs, hasInFlightTool: activeToolAgentIDs.contains(rhs.id))
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                if lhs.lastUpdated != rhs.lastUpdated {
                    return lhs.lastUpdated > rhs.lastUpdated
                }
                return lhs.id < rhs.id
            }
            guard let bestAgent = sortedCandidates.first else {
                return nil
            }

            let latestTool = inFlightTools.values
                .filter { $0.agentID == bestAgent.id }
                .sorted { lhs, rhs in
                    if lhs.startedAt != rhs.startedAt {
                        return lhs.startedAt > rhs.startedAt
                    }
                    return lhs.toolCallID < rhs.toolCallID
                }
                .first
                ?? inFlightTools.values
                .filter { matchedAgentIDs.contains($0.agentID) }
                .sorted { lhs, rhs in
                    if lhs.startedAt != rhs.startedAt {
                        return lhs.startedAt > rhs.startedAt
                    }
                    return lhs.toolCallID < rhs.toolCallID
                }
                .first

            let body: String
            if let override = TerminalSessionInfo.nonEmpty(detailOverride) {
                body = override
            } else if let latestTool {
                body = Self.formatToolPreview(toolName: latestTool.toolName, preview: latestTool.preview)
            } else if let convTitle = TerminalSessionInfo.nonEmpty(bestAgent.conversationTitle) {
                body = convTitle
            } else if let programTitle = TerminalSessionInfo.nonEmpty(bestAgent.terminalInfo?.programTitle)
                ?? matchingProgramTitles.first {
                body = programTitle
            } else if let subtitle = TerminalSessionInfo.nonEmpty(bestAgent.subtitle) {
                body = subtitle
            } else {
                body = "终端等待确认"
            }

            let notice = ExtensionNotice(
                id: Self.paneWaitNoticeID(for: cleanPaneID),
                source: bestAgent.name,
                title: "\(bestAgent.name) 等待终端确认",
                body: body,
                badgeText: "终端待确认",
                company: bestAgent.company,
                priority: .urgent,
                style: .warning,
                autoExpand: true,
                persistUntilDismissed: true,
                createdAt: now,
                actionLabel: "聚焦终端",
                actionPayload: "focus-agent:\(bestAgent.id)"
            )
            _ = pushExtensionNotice(notice)
            return notice

        case "working", "idle", "done", "error", "exited", "closed":
            dismissExtensionNotice(id: Self.paneWaitNoticeID(for: cleanPaneID))
            for id in matchedAgentIDs {
                dismissExtensionNotice(id: Self.transcriptWaitNoticeID(for: id))
            }
            return nil

        default:
            return nil
        }
    }

    @discardableResult
    public mutating func handleTranscriptStepStatus(
        agentID: String,
        isWaitingForUser: Bool,
        isTerminalStep: Bool,
        toolName: String? = nil,
        preview: String? = nil,
        now: Date = Date()
    ) -> ExtensionNotice? {
        if isTerminalStep {
            clearInFlightTools(forAgentID: agentID)
            dismissExtensionNotice(id: Self.transcriptWaitNoticeID(for: agentID))
            return nil
        }

        if isWaitingForUser {
            let agent = allAgents[agentID]
            let latestTool = inFlightTools.values
                .filter { $0.agentID == agentID }
                .sorted { lhs, rhs in
                    if lhs.startedAt != rhs.startedAt {
                        return lhs.startedAt > rhs.startedAt
                    }
                    return lhs.toolCallID < rhs.toolCallID
                }
                .first

            guard agent != nil || latestTool != nil else {
                return nil
            }

            let agentName = agent?.name ?? latestTool?.agentName ?? "agy CLI"
            let company = agent?.company ?? latestTool?.company ?? .google
            let cleanTool = TerminalSessionInfo.nonEmpty(toolName)
            let cleanPreview = TerminalSessionInfo.nonEmpty(preview)

            let body: String
            if let cleanTool, let cleanPreview {
                body = Self.formatToolPreview(toolName: cleanTool, preview: cleanPreview)
            } else if let cleanTool {
                body = cleanTool
            } else if let cleanPreview {
                body = cleanPreview
            } else if let latestTool {
                body = Self.formatToolPreview(toolName: latestTool.toolName, preview: latestTool.preview)
            } else if let convTitle = TerminalSessionInfo.nonEmpty(agent?.conversationTitle) {
                body = convTitle
            } else if let subtitle = TerminalSessionInfo.nonEmpty(agent?.subtitle) {
                body = subtitle
            } else {
                body = "终端等待确认"
            }

            let notice = ExtensionNotice(
                id: Self.transcriptWaitNoticeID(for: agentID),
                source: agentName,
                title: "\(agentName) 等待终端确认",
                body: body,
                badgeText: "终端待确认",
                company: company,
                priority: .urgent,
                style: .warning,
                autoExpand: true,
                persistUntilDismissed: true,
                createdAt: now,
                actionLabel: "聚焦终端",
                actionPayload: "focus-agent:\(agentID)"
            )
            _ = pushExtensionNotice(notice)
            return notice
        }

        dismissExtensionNotice(id: Self.transcriptWaitNoticeID(for: agentID))
        return nil
    }

    private static func paneAgentSelectionRank(_ agent: AgentInstance, hasInFlightTool: Bool) -> Int {
        if agent.isDeepIntegrated && hasInFlightTool {
            return 0
        }
        if agent.isDeepIntegrated {
            return 1
        }
        if hasInFlightTool {
            return 2
        }
        return 3
    }

    private static func formatToolPreview(toolName: String, preview: String) -> String {
        let trimmedPreview = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPreview.isEmpty || trimmedPreview == toolName {
            return toolName
        }
        return "\(toolName) · \(trimmedPreview)"
    }

    public mutating func clearSavedApprovalRules() {
        policyEngine = ApprovalPolicyEngine()
    }

    private mutating func dismissPaneWaitNoticeIfOwned(
        by agentID: String,
        fallbackBucket: AgentTreeNode? = nil
    ) {
        let directAgent = allAgents[agentID]
        if let directPaneID = TerminalSessionInfo.nonEmpty(directAgent?.terminalInfo?.paneID) {
            let noticeID = Self.paneWaitNoticeID(for: directPaneID)
            if directAgent?.isSubagent == true {
                if let notice = extensionNotices.first(where: { $0.id == noticeID }),
                   notice.actionPayload == "focus-agent:\(agentID)" {
                    dismissExtensionNotice(id: noticeID)
                }
            } else {
                dismissExtensionNotice(id: noticeID)
            }
            return
        }
        guard let bucket = fallbackBucket ?? resolvedBucket(for: agentID),
              let paneID = TerminalSessionInfo.nonEmpty(bucket.agent.terminalInfo?.paneID) else {
            return
        }
        let noticeID = Self.paneWaitNoticeID(for: paneID)
        guard let notice = extensionNotices.first(where: { $0.id == noticeID }) else {
            return
        }
        if notice.actionPayload == "focus-agent:\(agentID)"
            || (directAgent?.isSubagent != true && notice.actionPayload == "focus-agent:\(bucket.id)") {
            dismissExtensionNotice(id: noticeID)
        }
    }

    private mutating func clearInFlightTools(
        forAgentID agentID: String,
        fallbackBucket: AgentTreeNode? = nil
    ) {
        let matchingIDs = inFlightTools.values
            .filter { $0.agentID == agentID }
            .map(\.toolCallID)
        for toolCallID in matchingIDs {
            inFlightTools.removeValue(forKey: toolCallID)
            dismissExtensionNotice(id: Self.terminalWaitNoticeID(for: toolCallID))
        }
        dismissExtensionNotice(id: Self.transcriptWaitNoticeID(for: agentID))
        dismissPaneWaitNoticeIfOwned(by: agentID, fallbackBucket: fallbackBucket)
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
        let completionPrefix = "completion:"
        if notice.id.hasPrefix(completionPrefix) {
            let targetAgentID = String(notice.id.dropFirst(completionPrefix.count))
            if let targetAgent = allAgents[targetAgentID] {
                if targetAgent.isSubagent {
                    return false
                }
                if notice.style == .completion && targetAgent.status.isWorking {
                    return false
                }
            }
        }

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
        if focusedNoticeID == id {
            focusedNoticeID = nil
        }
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
        focusedNoticeID = nil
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
            focusedNoticeID = nil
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
        if tab != .unhandled {
            focusedNoticeID = nil
        }
        if case .expanded = presentationMode {
            presentationMode = .expanded(tab)
        }
    }

    public mutating func collapse() {
        focusedNoticeID = nil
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
    public var visibleAgentTree: [AgentTreeNode] { state.visibleAgentTree }
    public var visibleRunningAgents: [AgentInstance] { state.visibleRunningAgents }
    public var preferredExpandedHeight: CGFloat { state.preferredExpandedHeight }
    public var currentConversationIDByPID: [Int32: String] { state.currentConversationIDByPID }
    public var conversationTitleByID: [String: String] { state.conversationTitleByID }
    public var discoveredSubagentsByParentID: [String: [AgentSubagentNode]] { state.discoveredSubagentsByParentID }
    public var collapsedRunningCompanies: [AICompany] { state.collapsedRunningCompanies }
    public var hasWorkingAgent: Bool { state.hasWorkingAgent }
    public var pendingApprovalCount: Int { state.pendingApprovalCount }
    public var retainedApprovalCount: Int { state.retainedApprovalCount }
    public var unhandledNotices: [ExtensionNotice] { state.unhandledNotices }
    public var unhandledNoticeCount: Int { state.unhandledNoticeCount }
    public var focusedNoticeID: String? { state.focusedNoticeID }
    public var hasUnhandledReminders: Bool { state.hasUnhandledReminders }
    public var centerReminderNotice: ExtensionNotice? { state.centerReminderNotice }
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

    public func updateConversationMetadata(
        conversationID: String,
        title: String?,
        parentConversationID: String?
    ) {
        state.updateConversationMetadata(
            conversationID: conversationID,
            title: title,
            parentConversationID: parentConversationID
        )
    }

    public func syncDiscoveredSubagents(
        parentConversationID: String,
        subagents: [AgentSubagentNode]
    ) {
        state.syncDiscoveredSubagents(
            parentConversationID: parentConversationID,
            subagents: subagents
        )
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
        graceInterval: TimeInterval = 5.0,
        isProcessAlive: (Int32) -> Bool = { _ in false }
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
            graceInterval: graceInterval,
            isProcessAlive: isProcessAlive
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

    public func openUnhandledNotice(id: String? = nil) {
        switch state.presentationMode {
        case .approval, .confirmation:
            return
        case .collapsed, .alertPeek, .expanded, .extensionAlert:
            break
        }
        alertPeekTask?.cancel()
        alertPeekTask = nil
        cancelApprovalAutoParkTask()
        isApprovalCardHovered = false
        cancelExtensionAlertTask()
        isExtensionAlertHovered = false
        state.openUnhandledNotice(id: id)
    }

    public func clearFocusedNotice() {
        state.clearFocusedNotice()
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

    public func resolvedAgentForFocus(_ agent: AgentInstance) -> AgentInstance {
        state.resolvedAgentForFocus(agent)
    }

    public func resolvedAgentForFocus(agentID: String) -> AgentInstance? {
        state.resolvedAgentForFocus(agentID: agentID)
    }

    public func handleToolActivity(
        _ event: ToolActivityEvent,
        baselineChildPIDs: Set<Int32> = []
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

        state.handleToolActivity(event, baselineChildPIDs: baselineChildPIDs)

        let currentAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            currentAlertID = active.id
        } else {
            currentAlertID = nil
        }

        persistIfChanged(prevQueue: prevQueue, prevRetained: prevRetained, prevNotices: prevNotices)
        if previousAlertID != nil && currentAlertID == nil {
            cancelExtensionAlertTask()
            isExtensionAlertHovered = false
            syncApprovalAutoParkTimer()
        }
    }

    @discardableResult
    public func handleTerminalPaneState(
        paneID: String,
        multiplexer: String = "Tern",
        state rawState: String,
        outcome: String? = nil,
        detailOverride: String? = nil,
        now: Date = Date()
    ) -> ExtensionNotice? {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let previousAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            previousAlertID = active.id
        } else {
            previousAlertID = nil
        }

        let notice = state.handleTerminalPaneState(
            paneID: paneID,
            multiplexer: multiplexer,
            state: rawState,
            outcome: outcome,
            detailOverride: detailOverride,
            now: now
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
        return notice
    }

    @discardableResult
    public func handleTranscriptStepStatus(
        agentID: String,
        isWaitingForUser: Bool,
        isTerminalStep: Bool,
        toolName: String? = nil,
        preview: String? = nil,
        now: Date = Date()
    ) -> ExtensionNotice? {
        let prevQueue = state.approvalQueue
        let prevRetained = state.retainedApprovals
        let prevNotices = state.extensionNotices

        let previousAlertID: String?
        if case .extensionAlert(let active) = state.presentationMode {
            previousAlertID = active.id
        } else {
            previousAlertID = nil
        }

        let notice = state.handleTranscriptStepStatus(
            agentID: agentID,
            isWaitingForUser: isWaitingForUser,
            isTerminalStep: isTerminalStep,
            toolName: toolName,
            preview: preview,
            now: now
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
        return notice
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
