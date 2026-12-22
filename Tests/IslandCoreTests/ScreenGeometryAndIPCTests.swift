import CoreGraphics
import XCTest
@testable import IslandCore

final class ScreenGeometryAndIPCTests: XCTestCase {
    private let sampleRequest = ApprovalRequest(
        id: "req-1",
        agentID: "agy-1",
        agentName: "AGY CLI",
        company: .google,
        conversationID: "conv-1",
        toolName: "run_command",
        commandPreview: "swift test",
        workingDirectory: "/Users/dev/project",
        reason: "Verify tests",
        riskLevel: .shellCommand,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000.25),
        timeoutSeconds: 90
    )

    private let sampleNotice = ExtensionNotice(
        id: "notice-1",
        source: "ci",
        title: "Build Finished",
        body: "All checks passed",
        badgeText: "OK",
        company: .custom("GitHub"),
        priority: .normal,
        autoExpand: true,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000.5),
        actionLabel: "Open",
        actionPayload: "https://example.com"
    )

    func testGeometryOnPhysicalNotchDisplay() {
        let screen = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 60, width: 1512, height: 888),
            safeAreaTop: 32,
            auxiliaryTopLeftWidth: 650,
            auxiliaryTopRightWidth: 650,
            backingScaleFactor: 2.0
        )
        XCTAssertTrue(screen.hasPhysicalNotch)

        let collapsedEmpty = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 0,
            screen: screen
        )
        XCTAssertEqual(collapsedEmpty.attachmentStyle, .notchMerged(earRadius: 11))
        XCTAssertEqual(collapsedEmpty.windowFrame.midX, screen.frame.midX, accuracy: 0.001)
        XCTAssertEqual(collapsedEmpty.windowFrame.maxY, screen.frame.maxY, accuracy: 0.001)
        XCTAssertEqual(collapsedEmpty.contentSize, CGSize(width: 148, height: 34))

        let collapsedRunning = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 2,
            screen: screen
        )
        XCTAssertEqual(collapsedRunning.attachmentStyle, .notchMerged(earRadius: 11))
        XCTAssertEqual(collapsedRunning.windowFrame.midX, screen.frame.midX, accuracy: 0.001)
        XCTAssertEqual(collapsedRunning.windowFrame.maxY, screen.frame.maxY, accuracy: 0.001)
        // Physical notch is 1512 - 650 - 650 = 212pt, so wings widen to at least 280pt
        XCTAssertGreaterThanOrEqual(collapsedRunning.contentSize.width, 280)
        XCTAssertEqual(collapsedRunning.contentSize.height, 34)

        let tallerNotchScreen = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 60, width: 1512, height: 880),
            safeAreaTop: 38,
            auxiliaryTopLeftWidth: 660,
            auxiliaryTopRightWidth: 660,
            backingScaleFactor: 2.0
        )
        let tallerCollapsed = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 1,
            screen: tallerNotchScreen
        )
        XCTAssertEqual(tallerCollapsed.contentSize.height, 38)

        let expanded = IslandGeometryCalculator.layoutFrame(
            for: .expanded(.running),
            runningCompanyCount: 2,
            screen: screen
        )
        XCTAssertEqual(expanded.attachmentStyle, .notchMerged(earRadius: 14))
        XCTAssertEqual(expanded.contentSize, CGSize(width: 452, height: 264))
        XCTAssertEqual(expanded.windowFrame.maxY, screen.frame.maxY, accuracy: 0.001)
    }

    func testGeometryOnExternalNonNotchDisplayWithMultiMonitorOffset() {
        let external = ScreenMetrics(
            frame: CGRect(x: 1512, y: -200, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1512, y: -200, width: 2560, height: 1415),
            safeAreaTop: 0,
            auxiliaryTopLeftWidth: 0,
            auxiliaryTopRightWidth: 0,
            backingScaleFactor: 2.0
        )
        XCTAssertFalse(external.hasPhysicalNotch)

        let collapsedIdle = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 0,
            screen: external
        )
        XCTAssertEqual(collapsedIdle.attachmentStyle, .notchMerged(earRadius: 11))
        XCTAssertEqual(collapsedIdle.contentSize, CGSize(width: 148, height: 32))
        XCTAssertEqual(collapsedIdle.windowFrame.midX, external.frame.midX, accuracy: 0.001)
        XCTAssertEqual(collapsedIdle.windowFrame.maxY, external.frame.maxY, accuracy: 0.001)

        let collapsedRunning = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 3,
            screen: external
        )
        XCTAssertEqual(collapsedRunning.attachmentStyle, .notchMerged(earRadius: 11))
        XCTAssertGreaterThanOrEqual(collapsedRunning.contentSize.width, 236)
        XCTAssertLessThanOrEqual(collapsedRunning.contentSize.width, 260)
        XCTAssertEqual(collapsedRunning.contentSize.height, 32)
        XCTAssertEqual(collapsedRunning.windowFrame.midX, external.frame.midX, accuracy: 0.001)
        XCTAssertEqual(collapsedRunning.windowFrame.maxY, external.frame.maxY, accuracy: 0.001)

        let alertPeek = IslandGeometryCalculator.layoutFrame(
            for: .alertPeek(sampleRequest),
            runningCompanyCount: 1,
            screen: external
        )
        XCTAssertEqual(alertPeek.contentSize, CGSize(width: 340, height: 36))

        let approval = IslandGeometryCalculator.layoutFrame(
            for: .approval(sampleRequest),
            runningCompanyCount: 1,
            screen: external
        )
        XCTAssertEqual(approval.contentSize, CGSize(width: 444, height: 206))

        let confirmation = IslandGeometryCalculator.layoutFrame(
            for: .confirmation(ConfirmationBanner(title: "OK", subtitle: "Done", isApproved: true)),
            runningCompanyCount: 1,
            screen: external
        )
        XCTAssertEqual(confirmation.contentSize, CGSize(width: 444, height: 168))

        let extensionAlert = IslandGeometryCalculator.layoutFrame(
            for: .extensionAlert(sampleNotice),
            runningCompanyCount: 1,
            screen: external
        )
        XCTAssertEqual(extensionAlert.contentSize, CGSize(width: 420, height: 164))
        XCTAssertEqual(extensionAlert.windowFrame.midX, external.frame.midX, accuracy: 0.001)
        XCTAssertEqual(extensionAlert.attachmentStyle, .notchMerged(earRadius: 14))
        XCTAssertEqual(extensionAlert.windowFrame.maxY, external.frame.maxY, accuracy: 0.001)
    }

    func testCollapsedGeometryWidensWhenWorkingAgentIsPresent() {
        let external = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            backingScaleFactor: 2.0
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(for: .collapsed, runningCompanyCount: 1, hasPhysicalNotch: false, hasWorkingAgent: false),
            CGSize(width: 236, height: 34)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(for: .collapsed, runningCompanyCount: 1, hasPhysicalNotch: false, hasWorkingAgent: true),
            CGSize(width: 308, height: 34)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(for: .collapsed, runningCompanyCount: 2, hasPhysicalNotch: false, hasWorkingAgent: true),
            CGSize(width: 320, height: 34)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(for: .collapsed, runningCompanyCount: 5, hasPhysicalNotch: false, hasWorkingAgent: true),
            CGSize(width: 340, height: 34)
        )

        let workingExternal = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 1,
            screen: external,
            hasWorkingAgent: true
        )
        XCTAssertEqual(workingExternal.contentSize.width, 308)

        let notchScreen = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 60, width: 1512, height: 888),
            safeAreaTop: 32,
            auxiliaryTopLeftWidth: 650,
            auxiliaryTopRightWidth: 650,
            backingScaleFactor: 2.0
        )
        // Physical notch is 212pt wide: +68 idle = 280pt, +124 working = 336pt
        let idleNotch = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 2,
            screen: notchScreen,
            hasWorkingAgent: false
        )
        XCTAssertEqual(idleNotch.contentSize.width, 280)

        let workingNotch = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 2,
            screen: notchScreen,
            hasWorkingAgent: true
        )
        XCTAssertEqual(workingNotch.contentSize.width, 336)
    }

    func testIPCJSONCodecRoundTripForAllPayloadCases() throws {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000.125)
        let sampleAgent = AgentInstance(
            id: "agy-1",
            name: "AGY CLI",
            company: .google,
            source: .agyCLI,
            status: .thinking,
            subtitle: "Analyzing diff",
            workspacePath: "/Users/dev/app",
            processIdentifier: 4321,
            bundleIdentifier: "com.google.agy",
            lastUpdated: timestamp,
            isDeepIntegrated: true,
            quickActionLabel: "聚焦"
        )
        let sampleResponse = ApprovalResponse(
            requestID: "req-1",
            decision: .allowSimilar,
            reason: "Trusted command",
            permissionOverrides: ["command(swift test)"],
            decidedAt: timestamp
        )

        let payloads: [IPCPayload] = [
            .agentUpsert(sampleAgent),
            .agentRemove(agentID: "agy-1"),
            .approvalRequest(sampleRequest),
            .approvalResponse(sampleResponse),
            .extensionNotice(sampleNotice),
            .ping,
            .pong(serverVersion: "0.1.0")
        ]

        for (index, payload) in payloads.enumerated() {
            let envelope = IPCEnvelope(
                protocolVersion: 1,
                messageID: "msg-\(index)",
                timestamp: timestamp,
                payload: payload
            )
            let lineData = try IPCJSONCodec.encodeLine(envelope)
            XCTAssertEqual(lineData.last, 0x0A, "Encoded IPC line must end with newline")
            let bodyData = lineData.dropLast()
            XCTAssertFalse(bodyData.contains(0x0A), "Encoded IPC JSON must be single-line compact JSON")

            let decoded = try IPCJSONCodec.decodeLine(lineData)
            XCTAssertEqual(decoded, envelope)
        }
    }

    func testIPCJSONCodecAcceptsStandardISO8601WithoutFractionalSecondsAndCRLF() throws {
        let raw = "{\"messageID\":\"m-1\",\"payload\":{\"ping\":{}},\"protocolVersion\":1,\"timestamp\":\"2026-12-20T17:07:33Z\"}\r\n"
        let decoded = try IPCJSONCodec.decodeLine(Data(raw.utf8))
        XCTAssertEqual(decoded.protocolVersion, 1)
        XCTAssertEqual(decoded.messageID, "m-1")
        XCTAssertEqual(decoded.payload, .ping)
    }

    func testIslandPaths() {
        let home = NSHomeDirectory()
        XCTAssertEqual(
            IslandPaths.appSupportDirectory,
            "\(home)/Library/Application Support/AIDynamicIsland"
        )
        XCTAssertEqual(
            IslandPaths.defaultSocketPath,
            "\(home)/Library/Application Support/AIDynamicIsland/island.sock"
        )
        XCTAssertEqual(
            IslandPaths.pendingTasksFilePath,
            "\(home)/Library/Application Support/AIDynamicIsland/pending-tasks.json"
        )
    }

    func testCollapsedGeometryWidensWhenPendingApprovalsArePresent() {
        let external = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            backingScaleFactor: 2.0
        )

        // Zero running companies widens to 248pt when pending approvals exist
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 0,
                hasPhysicalNotch: false,
                hasWorkingAgent: false,
                hasPendingApprovals: true
            ),
            CGSize(width: 248, height: 34)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.layoutFrame(
                for: .collapsed,
                runningCompanyCount: 0,
                screen: external,
                hasWorkingAgent: false,
                hasPendingApprovals: true
            ).contentSize.width,
            248
        )

        // 1+ running companies without working agent uses 272 + extra * 10 capped at 304
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 1,
                hasPhysicalNotch: false,
                hasWorkingAgent: false,
                hasPendingApprovals: true
            ),
            CGSize(width: 272, height: 34)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 2,
                hasPhysicalNotch: false,
                hasWorkingAgent: false,
                hasPendingApprovals: true
            ),
            CGSize(width: 282, height: 34)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 5,
                hasPhysicalNotch: false,
                hasWorkingAgent: false,
                hasPendingApprovals: true
            ),
            CGSize(width: 302, height: 34)
        )

        // Working agent still takes precedence over pending approval width
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .collapsed,
                runningCompanyCount: 1,
                hasPhysicalNotch: false,
                hasWorkingAgent: true,
                hasPendingApprovals: true
            ),
            CGSize(width: 308, height: 34)
        )

        // Physical notch is 1512 - 650 - 650 = 212pt
        let notchScreen = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 60, width: 1512, height: 888),
            safeAreaTop: 32,
            auxiliaryTopLeftWidth: 650,
            auxiliaryTopRightWidth: 650,
            backingScaleFactor: 2.0
        )
        // 0 companies + pending approvals -> 212 + 92 = 304pt
        XCTAssertEqual(
            IslandGeometryCalculator.layoutFrame(
                for: .collapsed,
                runningCompanyCount: 0,
                screen: notchScreen,
                hasWorkingAgent: false,
                hasPendingApprovals: true
            ).contentSize.width,
            304
        )
        // 2 companies + pending approvals (idle) -> max(282, 212 + 92) = 304pt
        XCTAssertEqual(
            IslandGeometryCalculator.layoutFrame(
                for: .collapsed,
                runningCompanyCount: 2,
                screen: notchScreen,
                hasWorkingAgent: false,
                hasPendingApprovals: true
            ).contentSize.width,
            304
        )
        // 2 companies + working + pending approvals -> max(320, 212 + 124) = 336pt
        XCTAssertEqual(
            IslandGeometryCalculator.layoutFrame(
                for: .collapsed,
                runningCompanyCount: 2,
                screen: notchScreen,
                hasWorkingAgent: true,
                hasPendingApprovals: true
            ).contentSize.width,
            336
        )
    }

    func testActiveScreenHitRectDoesNotBlockWindowsBelowCollapsedIsland() {
        let screen = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1050),
            safeAreaTop: 0,
            auxiliaryTopLeftWidth: 0,
            auxiliaryTopRightWidth: 0,
            backingScaleFactor: 2.0
        )
        let panelFrame = CGRect(x: 700, y: 760, width: 520, height: 320)

        let collapsedLayout = IslandGeometryCalculator.layoutFrame(
            for: .collapsed,
            runningCompanyCount: 1,
            screen: screen,
            hasWorkingAgent: false
        )
        let collapsedHitRect = IslandGeometryCalculator.activeScreenHitRect(
            for: collapsedLayout,
            panelFrame: panelFrame
        )

        // System Settings traffic lights at X=720, Y_cg=270 (Y_appkit=810) lie inside panelFrame
        // but well outside the collapsed island's active hit rect.
        let systemSettingsTopLeft = CGPoint(x: 720, y: 810)
        XCTAssertTrue(panelFrame.contains(systemSettingsTopLeft))
        XCTAssertFalse(collapsedHitRect.contains(systemSettingsTopLeft))
        XCTAssertTrue(
            IslandGeometryCalculator.shouldIgnoreMouseEvents(
                mouseLocation: systemSettingsTopLeft,
                activeScreenRect: collapsedHitRect,
                currentlyIgnoringMouseEvents: false,
                pressedMouseButtons: 0
            )
        )

        // Point inside the collapsed pill and point at the exact top edge of the screen hit the island.
        let insidePill = CGPoint(x: 960, y: 1065)
        let exactTopEdge = CGPoint(x: 960, y: 1080)
        XCTAssertTrue(collapsedHitRect.contains(insidePill))
        XCTAssertTrue(collapsedHitRect.contains(exactTopEdge))
        XCTAssertFalse(
            IslandGeometryCalculator.shouldIgnoreMouseEvents(
                mouseLocation: insidePill,
                activeScreenRect: collapsedHitRect,
                currentlyIgnoringMouseEvents: true,
                pressedMouseButtons: 0
            )
        )

        // Expanded dock hit rect covers card contents while leaving transparent area below pass-through.
        let expandedLayout = IslandGeometryCalculator.layoutFrame(
            for: .expanded(.running),
            runningCompanyCount: 1,
            screen: screen
        )
        let expandedHitRect = IslandGeometryCalculator.activeScreenHitRect(
            for: expandedLayout,
            panelFrame: panelFrame
        )
        XCTAssertTrue(expandedHitRect.contains(CGPoint(x: 960, y: 920)))
        XCTAssertFalse(expandedHitRect.contains(CGPoint(x: 960, y: 790)))
    }

    func testShouldIgnoreMouseEventsPreservesStateDuringActiveDrags() {
        let hitRect = CGRect(x: 825, y: 1042, width: 270, height: 40)

        // Dragging another app window across the notch keeps pass-through enabled.
        XCTAssertTrue(
            IslandGeometryCalculator.shouldIgnoreMouseEvents(
                mouseLocation: CGPoint(x: 960, y: 1060),
                activeScreenRect: hitRect,
                currentlyIgnoringMouseEvents: true,
                pressedMouseButtons: 1
            )
        )

        // Pressing inside the island and dragging slightly outside keeps delivery active until mouseUp.
        XCTAssertFalse(
            IslandGeometryCalculator.shouldIgnoreMouseEvents(
                mouseLocation: CGPoint(x: 960, y: 900),
                activeScreenRect: hitRect,
                currentlyIgnoringMouseEvents: false,
                pressedMouseButtons: 1
            )
        )

        // Empty hit rect always passes through when idle.
        XCTAssertTrue(
            IslandGeometryCalculator.shouldIgnoreMouseEvents(
                mouseLocation: CGPoint(x: 960, y: 1060),
                activeScreenRect: .zero,
                currentlyIgnoringMouseEvents: false,
                pressedMouseButtons: 0
            )
        )
    }

    func testExpandedGeometryHonorsAndClampsExpandedHeight() {
        let screen = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 60, width: 1512, height: 888),
            safeAreaTop: 32,
            auxiliaryTopLeftWidth: 650,
            auxiliaryTopRightWidth: 650,
            backingScaleFactor: 2.0
        )

        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .expanded(.running),
                runningCompanyCount: 1,
                hasPhysicalNotch: true,
                expandedHeight: nil
            ),
            CGSize(width: 452, height: 264)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .expanded(.running),
                runningCompanyCount: 1,
                hasPhysicalNotch: true,
                expandedHeight: 200
            ),
            CGSize(width: 452, height: 264)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .expanded(.running),
                runningCompanyCount: 1,
                hasPhysicalNotch: true,
                expandedHeight: 332
            ),
            CGSize(width: 452, height: 332)
        )
        XCTAssertEqual(
            IslandGeometryCalculator.contentSize(
                for: .expanded(.running),
                runningCompanyCount: 1,
                hasPhysicalNotch: true,
                expandedHeight: 450
            ),
            CGSize(width: 452, height: 392)
        )

        let defaultLayout = IslandGeometryCalculator.layoutFrame(
            for: .expanded(.running),
            runningCompanyCount: 1,
            screen: screen
        )
        XCTAssertEqual(defaultLayout.contentSize, CGSize(width: 452, height: 264))
        XCTAssertEqual(defaultLayout.windowFrame.maxY, screen.frame.maxY, accuracy: 0.001)

        let customLayout = IslandGeometryCalculator.layoutFrame(
            for: .expanded(.running),
            runningCompanyCount: 1,
            screen: screen,
            expandedHeight: 340
        )
        XCTAssertEqual(customLayout.contentSize, CGSize(width: 452, height: 340))
        XCTAssertEqual(customLayout.windowFrame.maxY, screen.frame.maxY, accuracy: 0.001)

        let clampedHighLayout = IslandGeometryCalculator.layoutFrame(
            for: .expanded(.running),
            runningCompanyCount: 1,
            screen: screen,
            expandedHeight: 500
        )
        XCTAssertEqual(clampedHighLayout.contentSize, CGSize(width: 452, height: 392))
        XCTAssertEqual(clampedHighLayout.windowFrame.maxY, screen.frame.maxY, accuracy: 0.001)
    }
}
