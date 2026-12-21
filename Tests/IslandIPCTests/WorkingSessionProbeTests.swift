import Foundation
import IslandCore
import XCTest
@testable import IslandIPC

final class WorkingSessionProbeTests: XCTestCase {
    private var tempDirectoryURL: URL!

    override func setUpWithError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aidi-probe-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirectoryURL = dir
    }

    override func tearDownWithError() throws {
        if let dir = tempDirectoryURL {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirectoryURL = nil
    }

    private func writeTranscript(_ contents: Data, name: String = "transcript.jsonl") throws -> String {
        let url = tempDirectoryURL.appendingPathComponent(name)
        try contents.write(to: url)
        return url.path
    }

    private func isoString(_ date: Date, fractional: Bool = false) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fractional
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter.string(from: date)
    }

    // MARK: - parseGetConversationResponse

    func testParseGetConversationResponseStates() {
        let running = Data(#"{"conversation":{"state":{"runState":"RUN_STATE_RUNNING"}}}"#.utf8)
        XCTAssertEqual(WorkingSessionProbe.parseGetConversationResponse(running), .running)

        let cancelling = Data(#"{"conversation":{"state":{"runState":"RUN_STATE_CANCELLING"}}}"#.utf8)
        XCTAssertEqual(WorkingSessionProbe.parseGetConversationResponse(cancelling), .cancelling)

        let idle = Data(#"{"conversation":{"state":{"runState":"RUN_STATE_IDLE"}}}"#.utf8)
        XCTAssertEqual(WorkingSessionProbe.parseGetConversationResponse(idle), .idle)

        let topLevelFallback = Data(#"{"state":{"runState":"RUN_STATE_IDLE"}}"#.utf8)
        XCTAssertEqual(WorkingSessionProbe.parseGetConversationResponse(topLevelFallback), .idle)

        let unknownState = Data(#"{"conversation":{"state":{"runState":"RUN_STATE_SOMETHING_ELSE"}}}"#.utf8)
        XCTAssertEqual(WorkingSessionProbe.parseGetConversationResponse(unknownState), .unknown)

        let invalidJSON = Data(#"{not-valid-json"#.utf8)
        XCTAssertEqual(WorkingSessionProbe.parseGetConversationResponse(invalidJSON), .unknown)

        XCTAssertEqual(WorkingSessionProbe.parseGetConversationResponse(Data()), .unknown)
    }

    // MARK: - isLoopbackAddress

    func testIsLoopbackAddress() {
        XCTAssertTrue(WorkingSessionProbe.isLoopbackAddress("localhost:51083"))
        XCTAssertTrue(WorkingSessionProbe.isLoopbackAddress("127.0.0.1:51083"))
        XCTAssertTrue(WorkingSessionProbe.isLoopbackAddress("[::1]:51083"))
        XCTAssertTrue(WorkingSessionProbe.isLoopbackAddress("http://localhost:51083"))
        XCTAssertTrue(WorkingSessionProbe.isLoopbackAddress("http://127.0.0.1:51083"))
        XCTAssertTrue(WorkingSessionProbe.isLoopbackAddress("http://[::1]:51083"))
        XCTAssertTrue(WorkingSessionProbe.isLoopbackAddress("::1"))

        XCTAssertFalse(WorkingSessionProbe.isLoopbackAddress("example.com:51083"))
        XCTAssertFalse(WorkingSessionProbe.isLoopbackAddress("https://localhost:51083"))
        XCTAssertFalse(WorkingSessionProbe.isLoopbackAddress("localhost.example.com:51083"))
        XCTAssertFalse(WorkingSessionProbe.isLoopbackAddress("localhost@example.com:51083"))
        XCTAssertFalse(WorkingSessionProbe.isLoopbackAddress("127.0.0.1:51083/evil"))
        XCTAssertFalse(WorkingSessionProbe.isLoopbackAddress(""))
    }

    // MARK: - inspectTranscriptTail

    func testInspectTranscriptTailCanceledAfterWorkingSince() throws {
        let workingSince = Date(timeIntervalSince1970: 1_700_000_000)
        let entryTime = isoString(workingSince.addingTimeInterval(3), fractional: true)
        let line = """
        {"type":"PLANNER_RESPONSE","status":"CANCELED","created_at":"\(entryTime)"}
        """
        let path = try writeTranscript(Data((line + "\n").utf8))

        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: path, workingSince: workingSince),
            .interruptedOrIdle
        )
    }

    func testInspectTranscriptTailDonePlannerWithoutToolCalls() throws {
        let workingSince = Date(timeIntervalSince1970: 1_700_000_000)
        let entryTime = isoString(workingSince.addingTimeInterval(5))

        let nilToolCalls = """
        {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(entryTime)"}
        """
        let nilPath = try writeTranscript(Data((nilToolCalls + "\n").utf8), name: "nil-tools.jsonl")
        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: nilPath, workingSince: workingSince),
            .interruptedOrIdle
        )

        let emptyToolCalls = """
        {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(entryTime)","tool_calls":[]}
        """
        let emptyPath = try writeTranscript(Data((emptyToolCalls + "\n").utf8), name: "empty-tools.jsonl")
        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: emptyPath, workingSince: workingSince),
            .interruptedOrIdle
        )
    }

    func testInspectTranscriptTailDonePlannerWithToolCallsIsInconclusive() throws {
        let workingSince = Date(timeIntervalSince1970: 1_700_000_000)
        let entryTime = isoString(workingSince.addingTimeInterval(5))
        let line = """
        {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(entryTime)","tool_calls":[{"name":"run_command"}]}
        """
        let path = try writeTranscript(Data((line + "\n").utf8))

        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: path, workingSince: workingSince),
            .inconclusive
        )
    }

    func testInspectTranscriptTailStaleDoneEntryIsInconclusive() throws {
        let workingSince = Date(timeIntervalSince1970: 1_700_000_000)
        let staleTime = isoString(workingSince.addingTimeInterval(-10))
        let line = """
        {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(staleTime)"}
        """
        let path = try writeTranscript(Data((line + "\n").utf8))

        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: path, workingSince: workingSince),
            .inconclusive
        )
    }

    func testInspectTranscriptTailUserInputAndMissingFileAreInconclusive() throws {
        let workingSince = Date(timeIntervalSince1970: 1_700_000_000)
        let entryTime = isoString(workingSince.addingTimeInterval(1))
        let line = """
        {"type":"USER_INPUT","status":"DONE","created_at":"\(entryTime)"}
        """
        let path = try writeTranscript(Data((line + "\n").utf8))

        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: path, workingSince: workingSince),
            .inconclusive
        )

        let missingPath = tempDirectoryURL.appendingPathComponent("does-not-exist.jsonl").path
        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: missingPath, workingSince: workingSince),
            .inconclusive
        )
    }

    func testInspectTranscriptTailMidWriteOrInvalidUTF8IsInconclusive() throws {
        let workingSince = Date(timeIntervalSince1970: 1_700_000_000)
        let entryTime = isoString(workingSince.addingTimeInterval(1))
        let contents = """
        {"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(entryTime)"}
        {"type":"PLANNER_RESPONSE","status":"DO
        """
        let partialPath = try writeTranscript(Data(contents.utf8), name: "partial.jsonl")
        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: partialPath, workingSince: workingSince),
            .inconclusive
        )

        let invalidUTF8Path = try writeTranscript(Data([0x7B, 0xFF, 0xFE, 0x0A]), name: "bad-utf8.jsonl")
        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: invalidUTF8Path, workingSince: workingSince),
            .inconclusive
        )
    }

    func testInspectTranscriptTailLargerThanTailLimitReadsLastValidEntry() throws {
        let workingSince = Date(timeIntervalSince1970: 1_700_000_000)
        let oldTime = isoString(workingSince.addingTimeInterval(-60))
        let newTime = isoString(workingSince.addingTimeInterval(4))
        let padding = String(repeating: "a", count: 40_000)
        let contents = """
        {"type":"USER_INPUT","status":"DONE","created_at":"\(oldTime)","text":"\(padding)"}
        {"type":"PLANNER_RESPONSE","status":"CANCELED","created_at":"\(newTime)"}
        """
        let path = try writeTranscript(Data((contents + "\n").utf8), name: "large.jsonl")

        XCTAssertEqual(
            WorkingSessionProbe.inspectTranscriptTail(atPath: path, workingSince: workingSince),
            .interruptedOrIdle
        )
    }

    // MARK: - queryConversationRunState & probe

    func testQueryConversationRunStateRejectsNonLoopback() async {
        let state = await WorkingSessionProbe.queryConversationRunState(
            lsAddress: "example.com:51083",
            csrfToken: "secret-token",
            conversationID: "conv-123"
        )
        XCTAssertEqual(state, .unknown)
    }

    func testProbeFallsBackToTranscriptWhenLSAddressIsNonLoopback() async throws {
        let workingSince = Date(timeIntervalSince1970: 1_700_000_000)
        let entryTime = isoString(workingSince.addingTimeInterval(2))
        let line = """
        {"type":"PLANNER_RESPONSE","status":"USER_CANCELLED","created_at":"\(entryTime)"}
        """
        let path = try writeTranscript(Data((line + "\n").utf8), name: "fallback.jsonl")

        let info = AgentSessionRuntimeInfo(
            agentID: "agy:conv-1",
            conversationID: "conv-1",
            transcriptPath: path,
            lsAddress: "example.com:51083",
            csrfToken: "secret-token"
        )

        let outcome = await WorkingSessionProbe.probe(runtimeInfo: info, workingSince: workingSince)
        XCTAssertEqual(outcome, .interruptedOrIdle)
    }
}
