import XCTest
@testable import IslandCore

final class MultiApprovalAndAwayRetentionTests: XCTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    private actor DecisionRecorder {
        private var responses: [ApprovalResponse] = []

        func append(_ response: ApprovalResponse) {
            responses.append(response)
        }

        func all() -> [ApprovalResponse] {
            responses
        }
    }

    private func makeAgent(
        id: String,
        name: String = "AGY CLI",
        company: AICompany = .google,
        status: AgentRunStatus = .waitingApproval,
        subtitle: String = "等待审批"
    ) -> AgentInstance {
        AgentInstance(
            id: id,
            name: name,
            company: company,
            source: .agyCLI,
            status: status,
            subtitle: subtitle,
            lastUpdated: fixedDate,
            isDeepIntegrated: true
        )
    }

    private func makeApproval(
        id: String,
        agentID: String = "agy-1",
        agentName: String = "AGY CLI",
        company: AICompany = .google,
        toolName: String = "run_command",
        commandPreview: String = "git push origin main",
        createdAt: Date? = nil,
        timeoutSeconds: Int = 60
    ) -> ApprovalRequest {
        ApprovalRequest(
            id: id,
            agentID: agentID,
            agentName: agentName,
            company: company,
            conversationID: "conv-\(id)",
            toolName: toolName,
            commandPreview: commandPreview,
            createdAt: createdAt ?? fixedDate,
            timeoutSeconds: timeoutSeconds
        )
    }

    private func makeNotice(
        id: String,
        autoExpand: Bool = true,
        title: String = "Task Done"
    ) -> ExtensionNotice {
        ExtensionNotice(
            id: id,
            source: "agy CLI",
            title: title,
            body: "All checks passed",
            badgeText: "完成",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: autoExpand,
            createdAt: fixedDate
        )
    }

    func testMultiApprovalNavigationDeferOverviewAndResume() {
        var state = IslandState()
        let req1 = makeApproval(id: "r1", commandPreview: "swift test")
        let req2 = makeApproval(id: "r2", commandPreview: "git status")
        let req3 = makeApproval(id: "r3", commandPreview: "ls -la")

        XCTAssertNil(state.selectNextApproval())
        XCTAssertNil(state.selectPreviousApproval())
        XCTAssertFalse(state.resumePendingApprovals())

        state.enqueueApproval(req1, now: fixedDate)
        state.enqueueApproval(req2, now: fixedDate)
        state.enqueueApproval(req3, now: fixedDate)
        state.advanceAlertPeekToApproval(requestID: "r1")

        XCTAssertEqual(state.currentApprovalIndex, 0)
        XCTAssertTrue(state.hasAnyPendingOrRetainedApprovals)

        // Wrap forward: r1 -> r2 -> r3 -> r1
        XCTAssertEqual(state.selectNextApproval(), req2)
        XCTAssertEqual(state.currentApprovalIndex, 1)
        XCTAssertEqual(state.presentationMode, .approval(req2))

        XCTAssertEqual(state.selectNextApproval(), req3)
        XCTAssertEqual(state.currentApprovalIndex, 2)

        XCTAssertEqual(state.selectNextApproval(), req1)
        XCTAssertEqual(state.currentApprovalIndex, 0)

        // Wrap backward: r1 -> r3 -> r2
        XCTAssertEqual(state.selectPreviousApproval(), req3)
        XCTAssertEqual(state.currentApprovalIndex, 2)
        XCTAssertEqual(state.selectPreviousApproval(), req2)
        XCTAssertEqual(state.currentApprovalIndex, 1)

        // Defer keeps queue intact and optionally marks unseen away flag
        state.deferCurrentApproval(markAway: true)
        XCTAssertEqual(state.presentationMode, .collapsed)
        XCTAssertEqual(state.approvalQueue.count, 3)
        XCTAssertTrue(state.hasUnseenAwayTasks)

        // Open overview clears unseen flag and navigates to unhandled tab
        state.openApprovalQueueOverview()
        XCTAssertEqual(state.selectedTab, .unhandled)
        XCTAssertEqual(state.presentationMode, .expanded(.unhandled))
        XCTAssertFalse(state.hasUnseenAwayTasks)

        // Resume opens first live approval
        state.hasUnseenAwayTasks = true
        XCTAssertTrue(state.resumePendingApprovals())
        XCTAssertFalse(state.hasUnseenAwayTasks)
        XCTAssertEqual(state.presentationMode, .approval(req1))

        // When only retained approvals exist, resume opens unhandled tab
        state.approvalQueue.removeAll()
        _ = state.enqueueApproval(req1, now: fixedDate)
        _ = state.retainApproval(id: "r1", reason: .timedOut, now: fixedDate)
        XCTAssertTrue(state.hasAnyPendingOrRetainedApprovals)
        XCTAssertTrue(state.resumePendingApprovals())
        XCTAssertFalse(state.hasUnseenAwayTasks)
        XCTAssertEqual(state.selectedTab, .unhandled)
        XCTAssertEqual(state.presentationMode, .expanded(.unhandled))
    }

    @MainActor
    func testAllowSimilarCascadesAcrossQueuedApprovalsAndDispatchesAllResponses() async {
        let recorder = DecisionRecorder()
        let store = IslandStore(
            confirmationDuration: .milliseconds(40),
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil,
            onApprovalDecision: { response in
                await recorder.append(response)
            }
        )

        store.upsertAgent(makeAgent(id: "a1"))
        store.upsertAgent(makeAgent(id: "a2"))
        store.upsertAgent(makeAgent(id: "a3"))

        let req1 = makeApproval(id: "g1", agentID: "a1", commandPreview: "git push origin main")
        let req2 = makeApproval(id: "g2", agentID: "a2", commandPreview: "git push origin feature")
        let req3 = makeApproval(id: "s1", agentID: "a3", commandPreview: "swift test")
        let req4 = makeApproval(id: "g3", agentID: "a1", commandPreview: "git   PUSH origin hotfix")

        store.enqueueApproval(req1, now: fixedDate)
        store.enqueueApproval(req2, now: fixedDate)
        store.enqueueApproval(req3, now: fixedDate)
        store.enqueueApproval(req4, now: fixedDate)
        store.advanceAlertPeekToApproval(requestID: "g1")

        let primary = store.resolveCurrentApproval(decision: .allowSimilar, now: fixedDate)
        XCTAssertEqual(primary?.requestID, "g1")
        XCTAssertEqual(primary?.decision, .allowSimilar)
        XCTAssertEqual(primary?.permissionOverrides, ["command(git push)"])

        // Only unrelated swift test remains in live queue
        XCTAssertEqual(store.approvalQueue.map(\.id), ["s1"])
        // Agents a1 and a2 no longer have waiting approvals; a3 still does
        XCTAssertEqual(store.allAgents["a1"]?.status, .active)
        XCTAssertEqual(store.allAgents["a2"]?.status, .active)
        XCTAssertEqual(store.allAgents["a3"]?.status, .waitingApproval)

        if case .confirmation(let banner) = store.presentationMode {
            XCTAssertTrue(banner.isApproved)
            XCTAssertEqual(banner.subtitle, "command(git push) · 同步放行 2 项队列")
        } else {
            XCTFail("Expected confirmation banner with cascade count")
        }

        try? await Task.sleep(for: .milliseconds(60))
        let dispatched = await recorder.all()
        XCTAssertEqual(dispatched.map(\.requestID), ["g1", "g2", "g3"])
        XCTAssertEqual(dispatched[0].decision, .allowSimilar)
        XCTAssertEqual(dispatched[1].decision, .allowOnce)
        XCTAssertEqual(dispatched[1].reason, "Auto-approved by similar approval rule")
        XCTAssertEqual(dispatched[1].permissionOverrides, ["command(git push)"])
        XCTAssertEqual(dispatched[2].decision, .allowOnce)
        XCTAssertEqual(dispatched[2].reason, "Auto-approved by similar approval rule")
        XCTAssertEqual(dispatched[2].permissionOverrides, ["command(git push)"])
    }

    @MainActor
    func testResolveAllPendingApprovalsBatchDeny() async {
        let recorder = DecisionRecorder()
        let store = IslandStore(
            confirmationDuration: .milliseconds(30),
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil,
            onApprovalDecision: { response in
                await recorder.append(response)
            }
        )

        store.upsertAgent(makeAgent(id: "a1"))
        store.upsertAgent(makeAgent(id: "a2"))

        let req1 = makeApproval(id: "b1", agentID: "a1", commandPreview: "rm -rf /tmp/a")
        let req2 = makeApproval(id: "b2", agentID: "a2", commandPreview: "git push origin main")
        store.enqueueApproval(req1, now: fixedDate)
        store.enqueueApproval(req2, now: fixedDate)
        store.advanceAlertPeekToApproval(requestID: "b1")

        let responses = store.resolveAllPendingApprovals(decision: .deny, reason: "Batch rejected", now: fixedDate)
        XCTAssertEqual(responses.map(\.requestID), ["b1", "b2"])
        XCTAssertTrue(responses.allSatisfy { $0.decision == .deny && $0.reason == "Batch rejected" })
        XCTAssertTrue(store.approvalQueue.isEmpty)
        XCTAssertEqual(store.allAgents["a1"]?.status, .active)
        XCTAssertEqual(store.allAgents["a2"]?.status, .active)

        if case .confirmation(let banner) = store.presentationMode {
            XCTAssertFalse(banner.isApproved)
            XCTAssertTrue(banner.title.contains("2"))
        } else {
            XCTFail("Expected negative confirmation banner")
        }

        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(store.presentationMode, .collapsed)
        let dispatched = await recorder.all()
        XCTAssertEqual(dispatched.map(\.requestID), ["b1", "b2"])
    }

    @MainActor
    func testTimeoutExpirationDisconnectRetentionAndWaitingAgentSync() {
        let store = IslandStore(
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil
        )
        store.upsertAgent(makeAgent(id: "a1"))
        store.upsertAgent(makeAgent(id: "a2"))

        let soon = makeApproval(id: "t1", agentID: "a1", createdAt: fixedDate, timeoutSeconds: 30)
        let later = makeApproval(id: "t2", agentID: "a1", createdAt: fixedDate, timeoutSeconds: 120)
        let disconnectReq = makeApproval(id: "d1", agentID: "a2", createdAt: fixedDate, timeoutSeconds: 300)

        store.enqueueApproval(soon, now: fixedDate)
        store.enqueueApproval(later, now: fixedDate)
        store.enqueueApproval(disconnectReq, now: fixedDate)
        store.advanceAlertPeekToApproval(requestID: "t1")

        // Expiring t1 moves it to retainedApprovals with .timedOut and switches to t2
        // Agent a1 stays .waitingApproval because t2 is still queued for a1
        let expired = store.expireStaleApprovals(now: fixedDate.addingTimeInterval(35))
        XCTAssertEqual(expired.map(\.id), ["t1"])
        XCTAssertEqual(expired.first?.reason, .timedOut)
        XCTAssertEqual(store.allAgents["a1"]?.status, .waitingApproval)
        XCTAssertEqual(store.presentationMode, .approval(later))
        XCTAssertTrue(store.hasUnseenAwayTasks)

        // Disconnect near expiry classifies as .timedOut; far from expiry classifies as .clientDisconnected
        let disconnected = store.handleApprovalDisconnected(
            ids: ["t2", "d1"],
            now: fixedDate.addingTimeInterval(119)
        )
        XCTAssertEqual(disconnected.count, 2)
        XCTAssertEqual(disconnected[0].id, "t2")
        XCTAssertEqual(disconnected[0].reason, .timedOut)
        XCTAssertEqual(disconnected[1].id, "d1")
        XCTAssertEqual(disconnected[1].reason, .clientDisconnected)

        XCTAssertTrue(store.approvalQueue.isEmpty)
        XCTAssertEqual(store.retainedApprovalCount, 3)
        XCTAssertEqual(store.allAgents["a1"]?.status, .active)
        XCTAssertEqual(store.allAgents["a2"]?.status, .active)
        XCTAssertEqual(store.presentationMode, .collapsed)
        XCTAssertEqual(store.totalUnhandledCount, 3)
    }

    func testRetainedApprovalDedupAndCapAtMax() {
        var state = IslandState()
        for idx in 0..<55 {
            let req = makeApproval(id: "cap-\(idx)", createdAt: fixedDate, timeoutSeconds: 10)
            state.enqueueApproval(req, now: fixedDate)
            _ = state.retainApproval(id: req.id, reason: .timedOut, now: fixedDate)
        }
        XCTAssertEqual(state.retainedApprovals.count, IslandState.maxRetainedApprovals)
        XCTAssertEqual(state.retainedApprovals.first?.id, "cap-54")
    }

    @MainActor
    func testPreApproveSimilarForRetainedMarksRetainedAndCascadesLiveQueue() async {
        let recorder = DecisionRecorder()
        let store = IslandStore(
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil,
            onApprovalDecision: { response in
                await recorder.append(response)
            }
        )
        store.upsertAgent(makeAgent(id: "a-live"))

        let retained1 = makeApproval(id: "ret-1", commandPreview: "git push origin main")
        let retained2 = makeApproval(id: "ret-2", commandPreview: "git push origin dev")
        let retainedOther = makeApproval(id: "ret-3", commandPreview: "swift test")
        let liveMatching = makeApproval(id: "live-1", agentID: "a-live", commandPreview: "git push origin release")
        let liveOther = makeApproval(id: "live-2", agentID: "a-other", commandPreview: "ls -la")

        store.enqueueApproval(retained1, now: fixedDate)
        store.enqueueApproval(retained2, now: fixedDate)
        store.enqueueApproval(retainedOther, now: fixedDate)
        _ = store.retainApproval(id: "ret-1", reason: .timedOut, now: fixedDate)
        _ = store.retainApproval(id: "ret-2", reason: .clientDisconnected, now: fixedDate)
        _ = store.retainApproval(id: "ret-3", reason: .timedOut, now: fixedDate)

        store.enqueueApproval(liveMatching, now: fixedDate)
        store.enqueueApproval(liveOther, now: fixedDate)
        store.openApprovalQueueOverview()

        let result = store.preApproveSimilarForRetained(id: "ret-1", now: fixedDate)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.rule, SimilarApprovalRule(toolName: "run_command", commandPrefix: "git push"))
        XCTAssertEqual(result?.cascadedLiveResponses.map(\.requestID), ["live-1"])
        XCTAssertEqual(store.approvalQueue.map(\.id), ["live-2"])
        XCTAssertEqual(store.allAgents["a-live"]?.status, .active)

        // Matching retained items are flagged; unrelated retained item is not
        XCTAssertEqual(store.retainedApprovals.first(where: { $0.id == "ret-1" })?.policyPreApproved, true)
        XCTAssertEqual(store.retainedApprovals.first(where: { $0.id == "ret-2" })?.policyPreApproved, true)
        XCTAssertEqual(store.retainedApprovals.first(where: { $0.id == "ret-3" })?.policyPreApproved, false)

        // Overview remains open
        XCTAssertEqual(store.presentationMode, .expanded(.unhandled))

        try? await Task.sleep(for: .milliseconds(40))
        let dispatched = await recorder.all()
        XCTAssertEqual(dispatched.map(\.requestID), ["live-1"])
        XCTAssertEqual(dispatched.first?.decision, .allowOnce)
        XCTAssertEqual(dispatched.first?.reason, "Auto-approved by similar approval rule")

        // Dismiss and clear helpers
        store.dismissRetainedApproval(id: "ret-1")
        XCTAssertEqual(store.retainedApprovalCount, 2)
        store.clearRetainedApprovals()
        XCTAssertEqual(store.retainedApprovalCount, 0)
    }

    @MainActor
    func testAwayAndReturnLifecycleResumesLiveOrOpensUnhandled() {
        var outcomes: [ReturnResumeOutcome] = []
        let store = IslandStore(
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil,
            onApprovalsResumed: { outcome in
                outcomes.append(outcome)
            }
        )

        // Case 1: User goes away during active approval; approval arrives while away without popping
        let req1 = makeApproval(id: "away-1", createdAt: fixedDate, timeoutSeconds: 60)
        store.enqueueApproval(req1, now: fixedDate)
        store.advanceAlertPeekToApproval(requestID: "away-1")

        store.markUserAway()
        XCTAssertTrue(store.isUserAway)
        XCTAssertEqual(store.presentationMode, .collapsed)
        XCTAssertTrue(store.hasUnseenAwayTasks)

        let req2 = makeApproval(id: "away-2", createdAt: fixedDate, timeoutSeconds: 60)
        store.enqueueApproval(req2, now: fixedDate)
        XCTAssertEqual(store.presentationMode, .collapsed)
        XCTAssertEqual(store.pendingApprovalCount, 2)

        // Completion notice while away is stored silently and flags unseen away tasks
        let notice = makeNotice(id: "away-notice", autoExpand: true)
        store.pushExtensionNotice(notice)
        XCTAssertEqual(store.presentationMode, .collapsed)
        XCTAssertEqual(store.unhandledNoticeCount, 1)

        // Returning before timeout resumes live approval
        let liveOutcome = store.handleUserReturned(now: fixedDate.addingTimeInterval(20))
        XCTAssertEqual(liveOutcome, .resumedLiveApproval(req1))
        XCTAssertFalse(store.isUserAway)
        XCTAssertFalse(store.hasUnseenAwayTasks)
        XCTAssertEqual(store.presentationMode, .approval(req1))

        // Case 2: Go away again and return after both approvals expire -> opens unhandled queue
        store.markUserAway()
        let expiredOutcome = store.handleUserReturned(now: fixedDate.addingTimeInterval(120))
        XCTAssertEqual(expiredOutcome, .openedUnhandledQueue(retainedCount: 2, noticeCount: 1))
        XCTAssertEqual(store.presentationMode, .expanded(.unhandled))
        XCTAssertEqual(store.selectedTab, .unhandled)
        XCTAssertFalse(store.hasUnseenAwayTasks)
        XCTAssertEqual(store.pendingApprovalCount, 0)
        XCTAssertEqual(store.retainedApprovalCount, 2)

        XCTAssertEqual(outcomes, [liveOutcome, expiredOutcome])

        // Case 3: Returning with no unseen tasks and no live queue returns .none
        store.collapse()
        let noopOutcome = store.handleUserReturned(now: fixedDate.addingTimeInterval(130))
        XCTAssertEqual(noopOutcome, .none)
        XCTAssertEqual(store.presentationMode, .collapsed)
    }

    @MainActor
    func testAutoParkTimerAndHoverPauseInIslandStore() async {
        let store = IslandStore(
            alertPeekDuration: .milliseconds(20),
            approvalAutoParkDuration: .milliseconds(80),
            approvalExpirationSweepInterval: nil
        )

        let req = makeApproval(id: "park-1", createdAt: fixedDate, timeoutSeconds: 60)
        store.enqueueApproval(req, now: fixedDate)
        store.advanceAlertPeekToApproval(requestID: "park-1")
        XCTAssertEqual(store.presentationMode, .approval(req))

        // Hover pauses auto-park timer
        store.setApprovalCardHovered(true)
        XCTAssertTrue(store.isApprovalCardHovered)
        try? await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(store.presentationMode, .approval(req))
        XCTAssertFalse(store.hasUnseenAwayTasks)

        // Unhover resumes auto-park timer and parks card cleanly with unseen flag
        store.setApprovalCardHovered(false)
        XCTAssertFalse(store.isApprovalCardHovered)
        try? await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(store.presentationMode, .collapsed)
        XCTAssertEqual(store.approvalQueue, [req])
        XCTAssertTrue(store.hasUnseenAwayTasks)
    }

    @MainActor
    func testWallClockSweepDoesNotSpuriouslyExpireHistoricalFixedDateRequests() async {
        let store = IslandStore(
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: .milliseconds(30)
        )

        // Request dated in 2023 but enqueued at fixedDate with 60s timeout
        let historical = makeApproval(id: "hist-1", createdAt: fixedDate, timeoutSeconds: 60)
        store.enqueueApproval(historical, now: fixedDate)
        store.advanceAlertPeekToApproval(requestID: "hist-1")

        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(store.approvalQueue, [historical])
        XCTAssertTrue(store.retainedApprovals.isEmpty)
        XCTAssertEqual(store.presentationMode, .approval(historical))

        // Request with tiny remaining duration relative to `now` DOES expire via wall-clock sweep
        let expiringSoon = makeApproval(id: "soon-1", createdAt: fixedDate, timeoutSeconds: 10)
        store.enqueueApproval(expiringSoon, now: fixedDate.addingTimeInterval(9.94))

        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.approvalQueue, [historical])
        XCTAssertEqual(store.retainedApprovals.map(\.id), ["soon-1"])
        XCTAssertEqual(store.retainedApprovals.first?.reason, .timedOut)
        store.cancelPendingTransitions()
    }

    @MainActor
    func testPendingTasksPersistenceSaveLoadClearAndRestartPromotion() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aidi-persistence-\(UUID().uuidString)", isDirectory: true)
        let nestedDir = tempDir.appendingPathComponent("nested", isDirectory: true)
        let fileURL = nestedDir.appendingPathComponent("pending-tasks.json", isDirectory: false)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let persistence = PendingTasksPersistence(fileURL: fileURL)
        XCTAssertNil(persistence.load())

        let store1 = IslandStore(
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil,
            persistence: persistence
        )

        let activeReq = makeApproval(id: "persist-active", commandPreview: "git push origin main")
        let oldRetainedReq = makeApproval(id: "persist-ret", commandPreview: "swift build")
        let notice = makeNotice(id: "persist-notice", autoExpand: false, title: "Saved Notice")

        store1.enqueueApproval(oldRetainedReq, now: fixedDate)
        _ = store1.retainApproval(id: "persist-ret", reason: .clientDisconnected, now: fixedDate)
        store1.enqueueApproval(activeReq, now: fixedDate)
        store1.pushExtensionNotice(notice)

        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: nestedDir.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o700)

        let loaded = persistence.load()
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.schemaVersion, 1)
        XCTAssertEqual(loaded?.activeApprovalsAtSave, [activeReq])
        XCTAssertEqual(loaded?.retainedApprovals.map(\.id), ["persist-ret"])
        XCTAssertEqual(loaded?.extensionNotices, [notice])

        // Simulate app restart restoring into a fresh store
        let store2 = IslandStore(
            approvalAutoParkDuration: nil,
            approvalExpirationSweepInterval: nil,
            persistence: persistence
        )
        let restartDate = fixedDate.addingTimeInterval(600)
        if let loaded {
            store2.restorePersistedSnapshot(loaded, now: restartDate)
        }

        XCTAssertTrue(store2.approvalQueue.isEmpty)
        XCTAssertEqual(store2.retainedApprovals.map(\.id), ["persist-active", "persist-ret"])
        XCTAssertEqual(store2.retainedApprovals[0].reason, .appRestarted)
        XCTAssertEqual(store2.retainedApprovals[0].retainedAt, restartDate)
        XCTAssertEqual(store2.retainedApprovals[1].reason, .clientDisconnected)
        XCTAssertEqual(store2.extensionNotices, [notice])
        XCTAssertTrue(store2.hasUnseenAwayTasks)

        persistence.clear()
        XCTAssertNil(persistence.load())
    }
}
