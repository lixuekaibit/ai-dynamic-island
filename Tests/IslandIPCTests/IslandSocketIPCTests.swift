import Darwin
import Foundation
import IslandCore
import XCTest
@testable import IslandIPC

private actor AsyncRecorder<Value: Sendable> {
    private(set) var items: [Value] = []
    private var waiters: [UUID: (Int, CheckedContinuation<[Value], Error>)] = [:]

    func append(_ value: Value) {
        items.append(value)
        resolveWaiters()
    }

    func waitForCount(_ count: Int, timeout: TimeInterval = 3.0) async throws -> [Value] {
        if items.count >= count {
            return items
        }
        let id = UUID()
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, timeout) * 1_000_000_000))
            self.timeoutWaiter(id: id)
        }
        defer { timeoutTask.cancel() }

        return try await withCheckedThrowingContinuation { continuation in
            if items.count >= count {
                continuation.resume(returning: items)
                return
            }
            waiters[id] = (count, continuation)
        }
    }

    private func resolveWaiters() {
        var remaining: [UUID: (Int, CheckedContinuation<[Value], Error>)] = [:]
        for (id, waiter) in waiters {
            if items.count >= waiter.0 {
                waiter.1.resume(returning: items)
            } else {
                remaining[id] = waiter
            }
        }
        waiters = remaining
    }

    private func timeoutWaiter(id: UUID) {
        if let waiter = waiters.removeValue(forKey: id) {
            waiter.1.resume(throwing: IslandSocketError.timedOut)
        }
    }
}

final class IslandSocketIPCTests: XCTestCase {
    private func makeSocketPath() -> String {
        let shortID = UUID().uuidString.prefix(12)
        return "/tmp/aidi-test-\(shortID).sock"
    }

    func testPingPongRoundTripAndSocketPermissions() throws {
        let socketPath = makeSocketPath()
        let server = IslandSocketServer(socketPath: socketPath)
        try server.start()
        defer { server.stop() }

        var info = stat()
        XCTAssertEqual(Darwin.lstat(socketPath, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        let client = IslandSocketClient(socketPath: socketPath)
        let version = try client.ping(timeout: 2.0)
        XCTAssertEqual(version, IslandCoreModule.version)

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }

    func testStaleSocketFileIsUnlinkedOnStart() throws {
        let socketPath = makeSocketPath()
        defer { _ = Darwin.unlink(socketPath) }

        FileManager.default.createFile(atPath: socketPath, contents: Data("stale".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath))

        let server = IslandSocketServer(socketPath: socketPath)
        try server.start()
        defer { server.stop() }

        let client = IslandSocketClient(socketPath: socketPath)
        XCTAssertEqual(try client.ping(timeout: 2.0), IslandCoreModule.version)
    }

    func testSocketPathTooLongThrows() {
        let longPath = "/tmp/" + String(repeating: "a", count: 120) + ".sock"
        let server = IslandSocketServer(socketPath: longPath)
        XCTAssertThrowsError(try server.start()) { error in
            XCTAssertEqual(error as? IslandSocketError, .socketPathTooLong)
        }

        let client = IslandSocketClient(socketPath: longPath)
        XCTAssertThrowsError(try client.ping(timeout: 0.5)) { error in
            XCTAssertEqual(error as? IslandSocketError, .socketPathTooLong)
        }
    }

    func testAgentUpsertRemoveAndClientActivity() async throws {
        let socketPath = makeSocketPath()
        let upserts = AsyncRecorder<AgentInstance>()
        let removals = AsyncRecorder<String>()
        let activity = AsyncRecorder<Bool>()

        let server = IslandSocketServer(
            socketPath: socketPath,
            handlers: .init(
                onAgentUpsert: { await upserts.append($0) },
                onAgentRemove: { await removals.append($0) },
                onClientActivity: { await activity.append($0) }
            )
        )
        try server.start()
        defer { server.stop() }

        let expectedAgent = AgentInstance(
            id: "agy:conv-42",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .thinking,
            subtitle: "Planning edits",
            workspacePath: "/tmp/workspace",
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )

        let client = IslandSocketClient(socketPath: socketPath)
        try client.sendOneWay(.agentUpsert(expectedAgent))
        try client.sendOneWay(.agentRemove(agentID: expectedAgent.id))

        let receivedUpserts = try await upserts.waitForCount(1)
        let receivedRemovals = try await removals.waitForCount(1)
        let receivedActivity = try await activity.waitForCount(2)

        XCTAssertEqual(receivedUpserts.first?.id, expectedAgent.id)
        XCTAssertEqual(receivedUpserts.first?.status, .thinking)
        XCTAssertEqual(receivedUpserts.first?.workspacePath, "/tmp/workspace")
        XCTAssertEqual(receivedRemovals, [expectedAgent.id])
        XCTAssertEqual(receivedActivity.first, true)
        XCTAssertEqual(receivedActivity.last, false)
    }

    func testExtensionNoticeDelivery() async throws {
        let socketPath = makeSocketPath()
        let notices = AsyncRecorder<ExtensionNotice>()

        let server = IslandSocketServer(
            socketPath: socketPath,
            handlers: .init(
                onExtensionNotice: { await notices.append($0) }
            )
        )
        try server.start()
        defer { server.stop() }

        let notice = ExtensionNotice(
            id: "notice-1",
            source: "ci-bot",
            title: "Build Finished",
            body: "All checks passed",
            badgeText: "CI",
            company: .google,
            priority: .high,
            style: .completion,
            autoExpand: true,
            actionLabel: "聚焦终端",
            actionPayload: "focus-agent:agy:1"
        )

        let client = IslandSocketClient(socketPath: socketPath)
        try client.sendOneWay(.extensionNotice(notice))

        let received = try await notices.waitForCount(1)
        XCTAssertEqual(received.first?.id, "notice-1")
        XCTAssertEqual(received.first?.title, "Build Finished")
        XCTAssertEqual(received.first?.autoExpand, true)
        XCTAssertEqual(received.first?.priority, .high)
        XCTAssertEqual(received.first?.style, .completion)
        XCTAssertEqual(received.first?.actionLabel, "聚焦终端")
        XCTAssertEqual(received.first?.actionPayload, "focus-agent:agy:1")
    }

    func testToolActivityDeliveryRoundTrip() async throws {
        let socketPath = makeSocketPath()
        let activities = AsyncRecorder<ToolActivityEvent>()

        let server = IslandSocketServer(
            socketPath: socketPath,
            handlers: .init(
                onToolActivity: { await activities.append($0) }
            )
        )
        try server.start()
        defer { server.stop() }

        let started = ToolActivityEvent(
            toolCallID: "tc-99",
            agentID: "agy:conv-99",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-99",
            toolName: "read_file",
            preview: "/Users/dev/.gemini/config/hooks.json",
            workingDirectory: "/tmp/repo",
            phase: .started,
            isCommandTool: false
        )
        var finished = started
        finished.phase = .finished

        let client = IslandSocketClient(socketPath: socketPath)
        try client.sendOneWay(.toolActivity(started))
        _ = try await activities.waitForCount(1)
        try client.sendOneWay(.toolActivity(finished))

        let received = try await activities.waitForCount(2)
        XCTAssertEqual(received.count, 2)
        XCTAssertEqual(received[0].toolCallID, "tc-99")
        XCTAssertEqual(received[0].phase, .started)
        XCTAssertEqual(received[1].toolCallID, "tc-99")
        XCTAssertEqual(received[1].phase, .finished)
    }

    func testSessionRuntimeInfoDeliveryRoundTrip() async throws {
        let socketPath = makeSocketPath()
        let runtimeInfos = AsyncRecorder<AgentSessionRuntimeInfo>()

        let server = IslandSocketServer(
            socketPath: socketPath,
            handlers: .init(
                onSessionRuntimeInfo: { await runtimeInfos.append($0) }
            )
        )
        try server.start()
        defer { server.stop() }

        let observedAt = Date(timeIntervalSince1970: 1_735_000_000.25)
        let info = AgentSessionRuntimeInfo(
            agentID: "agy:conv-rt-1",
            conversationID: "conv-rt-1",
            transcriptPath: "/Users/dev/.agy/conv-rt-1.jsonl",
            lsAddress: "127.0.0.1:43210",
            csrfToken: "csrf-xyz",
            agentPID: 5678,
            observedAt: observedAt
        )

        let client = IslandSocketClient(socketPath: socketPath)
        try client.sendOneWay(.sessionRuntimeInfo(info))

        let received = try await runtimeInfos.waitForCount(1)
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first, info)
    }

    func testBlockingApprovalDecisionsRoundTrip() async throws {
        let decisions: [(ApprovalDecisionKind, String?, [String])] = [
            (.allowOnce, nil, []),
            (.allowSimilar, nil, ["command(git status)"]),
            (.deny, "Blocked by reviewer", [])
        ]

        for (index, item) in decisions.enumerated() {
            let socketPath = makeSocketPath()
            let requestRecorder = AsyncRecorder<ApprovalRequest>()
            let server = IslandSocketServer(
                socketPath: socketPath,
                handlers: .init(
                    onApprovalRequest: { request in
                        await requestRecorder.append(request)
                        return nil
                    }
                )
            )
            try server.start()
            defer { server.stop() }

            let request = ApprovalRequest(
                id: "req-\(index)",
                agentID: "agy:conv-\(index)",
                agentName: "agy CLI",
                company: .google,
                conversationID: "conv-\(index)",
                toolName: "run_command",
                commandPreview: "git status",
                workingDirectory: "/tmp",
                timeoutSeconds: 10
            )

            let expectedResponse = ApprovalResponse(
                requestID: request.id,
                decision: item.0,
                reason: item.1,
                permissionOverrides: item.2
            )

            let clientTask = Task.detached(priority: .userInitiated) {
                let client = IslandSocketClient(socketPath: socketPath)
                return try client.requestApproval(request, timeout: 5.0)
            }

            let receivedRequests = try await requestRecorder.waitForCount(1)
            XCTAssertEqual(receivedRequests.first?.id, request.id)

            let delivered = await server.sendApprovalResponse(expectedResponse)
            XCTAssertTrue(delivered)

            let secondAttempt = await server.sendApprovalResponse(expectedResponse)
            XCTAssertFalse(secondAttempt)

            let clientResponse = try await clientTask.value
            XCTAssertEqual(clientResponse.requestID, expectedResponse.requestID)
            XCTAssertEqual(clientResponse.decision, expectedResponse.decision)
            XCTAssertEqual(clientResponse.reason, expectedResponse.reason)
            XCTAssertEqual(clientResponse.permissionOverrides, expectedResponse.permissionOverrides)
        }
    }

    func testImmediateAutoApproveResponse() async throws {
        let socketPath = makeSocketPath()
        let server = IslandSocketServer(
            socketPath: socketPath,
            handlers: .init(
                onApprovalRequest: { request in
                    ApprovalResponse(
                        requestID: request.id,
                        decision: .allowOnce,
                        reason: "Auto-approved by rule"
                    )
                }
            )
        )
        try server.start()
        defer { server.stop() }

        let request = ApprovalRequest(
            id: "auto-1",
            agentID: "agy:auto",
            agentName: "agy CLI",
            company: .google,
            conversationID: "auto",
            toolName: "run_command",
            commandPreview: "swift --version",
            timeoutSeconds: 5
        )

        let clientTask = Task.detached {
            try IslandSocketClient(socketPath: socketPath).requestApproval(request, timeout: 5.0)
        }

        let response = try await clientTask.value
        XCTAssertEqual(response.requestID, "auto-1")
        XCTAssertEqual(response.decision, .allowOnce)
        XCTAssertEqual(response.reason, "Auto-approved by rule")
    }

    func testConcurrentApprovalsAndDisconnectedClientCleanup() async throws {
        let socketPath = makeSocketPath()
        let received = AsyncRecorder<ApprovalRequest>()
        let server = IslandSocketServer(
            socketPath: socketPath,
            handlers: .init(
                onApprovalRequest: { request in
                    await received.append(request)
                    return nil
                }
            )
        )
        try server.start()
        defer { server.stop() }

        let requestA = ApprovalRequest(
            id: "concurrent-a",
            agentID: "agy:a",
            agentName: "agy CLI",
            company: .google,
            conversationID: "a",
            toolName: "run_command",
            commandPreview: "echo a",
            timeoutSeconds: 5
        )
        let requestB = ApprovalRequest(
            id: "concurrent-b",
            agentID: "agy:b",
            agentName: "agy CLI",
            company: .google,
            conversationID: "b",
            toolName: "run_command",
            commandPreview: "echo b",
            timeoutSeconds: 5
        )
        let requestShort = ApprovalRequest(
            id: "disconnect-early",
            agentID: "agy:short",
            agentName: "agy CLI",
            company: .google,
            conversationID: "short",
            toolName: "run_command",
            commandPreview: "sleep 1",
            timeoutSeconds: 1
        )

        let taskA = Task.detached {
            try IslandSocketClient(socketPath: socketPath).requestApproval(requestA, timeout: 5.0)
        }
        let taskB = Task.detached {
            try IslandSocketClient(socketPath: socketPath).requestApproval(requestB, timeout: 5.0)
        }
        let taskShort = Task.detached {
            try IslandSocketClient(socketPath: socketPath).requestApproval(requestShort, timeout: 0.25)
        }

        _ = try await received.waitForCount(3)

        do {
            _ = try await taskShort.value
            XCTFail("Expected timeout error for short client")
        } catch {
            XCTAssertEqual(error as? IslandSocketError, .timedOut)
        }

        // Wait briefly for server read loop to observe EOF and unregister pending approval.
        try await Task.sleep(nanoseconds: 150_000_000)

        let deliveredToGone = await server.sendApprovalResponse(
            ApprovalResponse(requestID: requestShort.id, decision: .allowOnce)
        )
        XCTAssertFalse(deliveredToGone)

        let deliveredB = await server.sendApprovalResponse(
            ApprovalResponse(requestID: requestB.id, decision: .deny, reason: "nope")
        )
        let deliveredA = await server.sendApprovalResponse(
            ApprovalResponse(requestID: requestA.id, decision: .allowOnce)
        )
        XCTAssertTrue(deliveredA)
        XCTAssertTrue(deliveredB)

        let responseA = try await taskA.value
        let responseB = try await taskB.value
        XCTAssertEqual(responseA.decision, .allowOnce)
        XCTAssertEqual(responseB.decision, .deny)
        XCTAssertEqual(responseB.reason, "nope")
    }

    func testOnApprovalDisconnectedFiresOnlyForUnansweredRequests() async throws {
        let socketPath = makeSocketPath()
        let received = AsyncRecorder<ApprovalRequest>()
        let disconnected = AsyncRecorder<[String]>()

        let server = IslandSocketServer(
            socketPath: socketPath,
            handlers: .init(
                onApprovalRequest: { request in
                    await received.append(request)
                    if request.id == "answered-immediate" {
                        return ApprovalResponse(
                            requestID: request.id,
                            decision: .allowOnce,
                            reason: "Auto-approved"
                        )
                    }
                    return nil
                },
                onApprovalDisconnected: { ids in
                    await disconnected.append(ids)
                }
            )
        )
        try server.start()
        defer { server.stop() }

        let immediateRequest = ApprovalRequest(
            id: "answered-immediate",
            agentID: "agy:immediate",
            agentName: "agy CLI",
            company: .google,
            conversationID: "immediate",
            toolName: "run_command",
            commandPreview: "echo immediate",
            timeoutSeconds: 5
        )
        let asyncRequest = ApprovalRequest(
            id: "answered-async",
            agentID: "agy:async",
            agentName: "agy CLI",
            company: .google,
            conversationID: "async",
            toolName: "run_command",
            commandPreview: "echo async",
            timeoutSeconds: 5
        )
        let droppedRequest = ApprovalRequest(
            id: "dropped-timeout",
            agentID: "agy:dropped",
            agentName: "agy CLI",
            company: .google,
            conversationID: "dropped",
            toolName: "run_command",
            commandPreview: "sleep 2",
            timeoutSeconds: 1
        )

        let immediateTask = Task.detached {
            try IslandSocketClient(socketPath: socketPath).requestApproval(immediateRequest, timeout: 5.0)
        }
        let asyncTask = Task.detached {
            try IslandSocketClient(socketPath: socketPath).requestApproval(asyncRequest, timeout: 5.0)
        }
        let droppedTask = Task.detached {
            try IslandSocketClient(socketPath: socketPath).requestApproval(droppedRequest, timeout: 0.25)
        }

        _ = try await received.waitForCount(3)

        let immediateResponse = try await immediateTask.value
        XCTAssertEqual(immediateResponse.decision, .allowOnce)

        let deliveredAsync = await server.sendApprovalResponse(
            ApprovalResponse(requestID: asyncRequest.id, decision: .allowOnce)
        )
        XCTAssertTrue(deliveredAsync)
        let asyncResponse = try await asyncTask.value
        XCTAssertEqual(asyncResponse.decision, .allowOnce)

        do {
            _ = try await droppedTask.value
            XCTFail("Expected timeout error for dropped client")
        } catch {
            XCTAssertEqual(error as? IslandSocketError, .timedOut)
        }

        let batches = try await disconnected.waitForCount(1)
        // Wait briefly to confirm answered connections closing do not trigger extra disconnect callbacks.
        try await Task.sleep(nanoseconds: 150_000_000)

        let allDisconnected = await disconnected.items.flatMap { $0 }
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(allDisconnected, ["dropped-timeout"])
    }

    func testConnectionFailureWhenServerOffline() {
        let missingPath = makeSocketPath()
        let client = IslandSocketClient(socketPath: missingPath)

        XCTAssertThrowsError(try client.ping(timeout: 0.5)) { error in
            guard case IslandSocketError.connectionFailed(let code) = error else {
                XCTFail("Expected connectionFailed, got \(error)")
                return
            }
            XCTAssertEqual(code, ENOENT)
        }

        let agent = AgentInstance(
            id: "agy:offline",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: .running,
            subtitle: "offline"
        )
        XCTAssertThrowsError(try client.sendOneWay(.agentUpsert(agent), connectTimeout: 0.5)) { error in
            guard case IslandSocketError.connectionFailed = error else {
                XCTFail("Expected connectionFailed, got \(error)")
                return
            }
        }
    }

    func testToolActivityMayRequireApprovalRoundTripOverCodecAndSocket() async throws {
        let fixedDate = Date(timeIntervalSince1970: 1_735_000_000.25)
        let eventFalse = ToolActivityEvent(
            toolCallID: "tc-flag-false",
            agentID: "agy:conv-flag",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-flag",
            toolName: "search_web",
            preview: "swift testing",
            workingDirectory: "/tmp/repo",
            phase: .started,
            isCommandTool: false,
            mayRequireApproval: false,
            timestamp: fixedDate
        )
        let eventTrue = ToolActivityEvent(
            toolCallID: "tc-flag-true",
            agentID: "agy:conv-flag",
            agentName: "agy CLI",
            company: .google,
            conversationID: "conv-flag",
            toolName: "ask_question",
            preview: "Proceed?",
            workingDirectory: "/tmp/repo",
            phase: .started,
            isCommandTool: false,
            mayRequireApproval: true,
            timestamp: fixedDate
        )

        // Direct IPCJSONCodec round-trip
        let encodedFalse = try IPCJSONCodec.encodeLine(IPCEnvelope(timestamp: fixedDate, payload: .toolActivity(eventFalse)))
        let decodedFalse = try IPCJSONCodec.decodeLine(encodedFalse)
        if case .toolActivity(let decoded) = decodedFalse.payload {
            XCTAssertEqual(decoded, eventFalse)
            XCTAssertFalse(decoded.mayRequireApproval)
        } else {
            XCTFail("Expected toolActivity payload for false case")
        }

        let encodedTrue = try IPCJSONCodec.encodeLine(IPCEnvelope(timestamp: fixedDate, payload: .toolActivity(eventTrue)))
        let decodedTrue = try IPCJSONCodec.decodeLine(encodedTrue)
        if case .toolActivity(let decoded) = decodedTrue.payload {
            XCTAssertEqual(decoded, eventTrue)
            XCTAssertTrue(decoded.mayRequireApproval)
        } else {
            XCTFail("Expected toolActivity payload for true case")
        }

        // Unix socket round-trip
        let socketPath = makeSocketPath()
        let activities = AsyncRecorder<ToolActivityEvent>()
        let server = IslandSocketServer(
            socketPath: socketPath,
            handlers: .init(
                onToolActivity: { await activities.append($0) }
            )
        )
        try server.start()
        defer { server.stop() }

        let client = IslandSocketClient(socketPath: socketPath)
        try client.sendOneWay(.toolActivity(eventFalse))
        try client.sendOneWay(.toolActivity(eventTrue))

        let received = try await activities.waitForCount(2)
        XCTAssertEqual(received.count, 2)
        let byID = Dictionary(uniqueKeysWithValues: received.map { ($0.toolCallID, $0) })
        XCTAssertEqual(byID["tc-flag-false"]?.mayRequireApproval, false)
        XCTAssertEqual(byID["tc-flag-true"]?.mayRequireApproval, true)
    }

    func testToolActivityLegacyPayloadWithoutMayRequireApprovalDefaultsToTrue() throws {
        let legacyJSON = """
        {
          "messageID": "legacy-msg-1",
          "payload": {
            "toolActivity": {
              "_0": {
                "agentID": "agy:conv-legacy",
                "agentName": "agy CLI",
                "company": { "google": {} },
                "conversationID": "conv-legacy",
                "isCommandTool": true,
                "phase": "started",
                "preview": "swift test",
                "timestamp": "2026-01-01T00:00:00.000Z",
                "toolCallID": "tc-legacy-1",
                "toolName": "run_command"
              }
            }
          },
          "protocolVersion": 1,
          "timestamp": "2026-01-01T00:00:00.000Z"
        }
        """

        let envelope = try IPCJSONCodec.decodeLine(Data(legacyJSON.utf8))
        guard case .toolActivity(let event) = envelope.payload else {
            XCTFail("Expected toolActivity payload, got \(envelope.payload)")
            return
        }

        XCTAssertEqual(event.toolCallID, "tc-legacy-1")
        XCTAssertEqual(event.agentID, "agy:conv-legacy")
        XCTAssertEqual(event.toolName, "run_command")
        XCTAssertEqual(event.phase, .started)
        XCTAssertTrue(event.isCommandTool)
        XCTAssertTrue(event.mayRequireApproval)
    }
}
