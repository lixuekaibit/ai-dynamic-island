import Foundation
import IslandCore

public enum ConversationRunState: String, Equatable, Sendable {
    case running = "RUN_STATE_RUNNING"
    case cancelling = "RUN_STATE_CANCELLING"
    case idle = "RUN_STATE_IDLE"
    case unknown
}

public struct ConversationSnapshot: Equatable, Sendable {
    public var conversationID: String
    public var runState: ConversationRunState
    public var title: String?
    public var parentConversationID: String?
    public var rootConversationID: String?

    public init(
        conversationID: String,
        runState: ConversationRunState,
        title: String? = nil,
        parentConversationID: String? = nil,
        rootConversationID: String? = nil
    ) {
        self.conversationID = conversationID
        self.runState = runState
        self.title = title
        self.parentConversationID = parentConversationID
        self.rootConversationID = rootConversationID
    }
}

public enum TranscriptStepStatus: Equatable, Sendable {
    case active
    case waitingForUser(toolName: String?, preview: String?)
    case done
    case error(message: String?)
    case canceled
    case unknown
}

public enum WorkingSessionProbeOutcome: Equatable, Sendable {
    case stillWorking
    case interruptedOrIdle
    case inconclusive
}

public enum WorkingSessionProbe {
    private static let tailByteLimit: UInt64 = 32_768
    private static let timestampToleranceSeconds: TimeInterval = 2.0
    private static let interruptedStatuses: Set<String> = [
        "CANCELED",
        "CANCELLED",
        "USER_CANCELED",
        "USER_CANCELLED",
        "INTERRUPTED",
        "ABORTED"
    ]
    private static let allowedLoopbackHosts: Set<String> = [
        "localhost",
        "127.0.0.1",
        "::1",
        "[::1]"
    ]

    public static func parseConversationSnapshot(_ data: Data) -> ConversationSnapshot? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let conversation = (root["conversation"] as? [String: Any]) ?? root
        guard let conversationID = trimmedNonEmpty(conversation["id"] as? String) else {
            return nil
        }

        let stateObject = conversation["state"] as? [String: Any]
        let runState = parseRunState(from: stateObject)
        let annotations = conversation["annotations"] as? [String: Any]
        let title = trimmedNonEmpty(annotations?["title"] as? String)
            ?? trimmedNonEmpty(stateObject?["summary"] as? String)
        let metadata = conversation["metadata"] as? [String: Any]
        let parentConversationID = trimmedNonEmpty(metadata?["parentConversationId"] as? String)
        let rootConversationID = trimmedNonEmpty(metadata?["rootConversationId"] as? String)

        return ConversationSnapshot(
            conversationID: conversationID,
            runState: runState,
            title: title,
            parentConversationID: parentConversationID,
            rootConversationID: rootConversationID
        )
    }

    public static func parseGetConversationResponse(_ data: Data) -> ConversationRunState {
        if let snapshot = parseConversationSnapshot(data) {
            return snapshot.runState
        }
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .unknown
        }

        let conversation = (root["conversation"] as? [String: Any]) ?? root
        return parseRunState(from: conversation["state"] as? [String: Any])
    }

    public static func parseListSubagentsResponse(
        _ data: Data,
        parentConversationID: String,
        now: Date = Date()
    ) -> [AgentSubagentNode] {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let conversations = root["conversations"] as? [[String: Any]] else {
            return []
        }

        let cleanParentID = trimmedNonEmpty(parentConversationID) ?? parentConversationID
        var nodes: [AgentSubagentNode] = []
        nodes.reserveCapacity(conversations.count)

        for entry in conversations {
            guard let id = trimmedNonEmpty(entry["id"] as? String),
                  id != cleanParentID else {
                continue
            }
            let stateObject = entry["state"] as? [String: Any]
            guard parseRunState(from: stateObject) == .running else {
                continue
            }
            let annotations = entry["annotations"] as? [String: Any]
            let title = trimmedNonEmpty(annotations?["title"] as? String)
                ?? trimmedNonEmpty(stateObject?["summary"] as? String)
                ?? "子任务"
            let rawUpdateTime = trimmedNonEmpty(stateObject?["lastModifiedTime"] as? String)
                ?? trimmedNonEmpty(entry["updateTime"] as? String)
                ?? trimmedNonEmpty(stateObject?["updateTime"] as? String)
                ?? trimmedNonEmpty(entry["updatedAt"] as? String)
                ?? trimmedNonEmpty(stateObject?["updatedAt"] as? String)
            let lastUpdated = rawUpdateTime.flatMap(parseISO8601Date) ?? now

            nodes.append(
                AgentSubagentNode(
                    id: "agy:\(id)",
                    conversationID: id,
                    parentConversationID: cleanParentID,
                    title: title,
                    status: .running,
                    lastUpdated: lastUpdated
                )
            )
        }

        return nodes
    }

    public static func isLoopbackAddress(_ lsAddress: String) -> Bool {
        let trimmed = lsAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }

        let stripped: String
        if let schemeRange = trimmed.range(of: "://") {
            let scheme = trimmed[..<schemeRange.lowerBound].lowercased()
            guard scheme == "http" else {
                return false
            }
            stripped = String(trimmed[schemeRange.upperBound...])
        } else {
            stripped = trimmed
        }

        guard !stripped.isEmpty else {
            return false
        }

        if stripped == "::1" || stripped == "::1/" {
            return true
        }

        guard let components = URLComponents(string: "http://\(stripped)"),
              components.scheme?.lowercased() == "http",
              components.user == nil,
              components.password == nil,
              components.path.isEmpty || components.path == "/",
              components.query == nil,
              components.fragment == nil,
              let host = components.host?.lowercased() else {
            return false
        }

        return allowedLoopbackHosts.contains(host)
    }

    public static func queryConversationSnapshot(
        lsAddress: String,
        csrfToken: String?,
        conversationID: String,
        timeout: TimeInterval = 1.0
    ) async -> ConversationSnapshot? {
        let trimmedConversationID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedConversationID.isEmpty,
              let data = await postLoopbackJSON(
                  lsAddress: lsAddress,
                  path: "/product.v1.ConversationService/GetConversation",
                  csrfToken: csrfToken,
                  payload: ["conversationId": trimmedConversationID],
                  timeout: timeout
              ) else {
            return nil
        }
        return parseConversationSnapshot(data)
    }

    public static func queryConversationRunState(
        lsAddress: String,
        csrfToken: String?,
        conversationID: String,
        timeout: TimeInterval = 1.0
    ) async -> ConversationRunState {
        let trimmedConversationID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedConversationID.isEmpty,
              let data = await postLoopbackJSON(
                  lsAddress: lsAddress,
                  path: "/product.v1.ConversationService/GetConversation",
                  csrfToken: csrfToken,
                  payload: ["conversationId": trimmedConversationID],
                  timeout: timeout
              ) else {
            return .unknown
        }
        return parseGetConversationResponse(data)
    }

    public static func listActiveSubagents(
        lsAddress: String,
        csrfToken: String?,
        parentConversationID: String,
        timeout: TimeInterval = 1.0,
        now: Date = Date()
    ) async -> [AgentSubagentNode] {
        let trimmedParentID = parentConversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedParentID.isEmpty,
              let data = await postLoopbackJSON(
                  lsAddress: lsAddress,
                  path: "/product.v1.ConversationService/ListConversations",
                  csrfToken: csrfToken,
                  payload: [
                      "parentConversationId": trimmedParentID,
                      "pageSize": 20
                  ],
                  timeout: timeout
              ) else {
            return []
        }
        return parseListSubagentsResponse(data, parentConversationID: trimmedParentID, now: now)
    }

    public static func inspectTranscriptTail(
        atPath path: String,
        workingSince: Date
    ) -> WorkingSessionProbeOutcome {
        guard let object = readLatestTranscriptEntry(atPath: path, since: workingSince) else {
            return .inconclusive
        }

        let status = trimmedNonEmpty(object["status"] as? String)?.uppercased()
        let type = trimmedNonEmpty(object["type"] as? String)?.uppercased()

        if let status, interruptedStatuses.contains(status) {
            return .interruptedOrIdle
        }

        if type == "PLANNER_RESPONSE", status == "DONE" {
            return hasNoToolCalls(object) ? .interruptedOrIdle : .inconclusive
        }

        return .inconclusive
    }

    public static func inspectLatestStepStatus(
        atPath path: String,
        since: Date
    ) -> TranscriptStepStatus {
        guard let object = readLatestTranscriptEntry(atPath: path, since: since) else {
            return .unknown
        }

        let status = trimmedNonEmpty(object["status"] as? String)?.uppercased()
        let type = trimmedNonEmpty(object["type"] as? String)?.uppercased()
        let errorMessage = trimmedNonEmpty(object["error"] as? String)
        let createdAt = (object["created_at"] as? String).flatMap(parseISO8601Date)

        guard let status else {
            return .unknown
        }

        if status == "WAITING_FOR_USER" {
            let toolCall = object["tool_call"] as? [String: Any]
            let lastToolCall = (object["tool_calls"] as? [[String: Any]])?.last
            let toolName = trimmedNonEmpty(object["tool_name"] as? String)
                ?? trimmedNonEmpty(object["toolName"] as? String)
                ?? trimmedNonEmpty(toolCall?["name"] as? String)
                ?? trimmedNonEmpty(lastToolCall?["name"] as? String)
            let preview = trimmedNonEmpty(object["content"] as? String)
                ?? trimmedNonEmpty(object["command"] as? String)
                ?? trimmedNonEmpty(toolCall?["command"] as? String)
                ?? trimmedNonEmpty(lastToolCall?["command"] as? String)
            return .waitingForUser(toolName: toolName, preview: preview)
        }

        if status == "ERROR" {
            // Require strict created_at >= since so a prior error step never clears a newly started tool.
            guard let createdAt, createdAt >= since else {
                return .unknown
            }
            return .error(message: errorMessage ?? trimmedNonEmpty(object["content"] as? String))
        }

        if interruptedStatuses.contains(status) {
            return .canceled
        }

        if status == "ACTIVE" {
            return .active
        }

        if status == "DONE" {
            // Require strict created_at >= since so a prior completed step never clears a newly started tool.
            guard let createdAt, createdAt >= since else {
                return .unknown
            }
            if type == "PLANNER_RESPONSE" {
                return hasNoToolCalls(object) ? .done : .unknown
            }
            return .done
        }

        return .unknown
    }

    private static func readLatestTranscriptEntry(
        atPath path: String,
        since: Date
    ) -> [String: Any]? {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty,
              let handle = FileHandle(forReadingAtPath: trimmedPath) else {
            return nil
        }
        defer { try? handle.close() }

        do {
            let fileSize = try handle.seekToEnd()
            guard fileSize > 0 else {
                return nil
            }
            let startOffset = fileSize > tailByteLimit ? (fileSize - tailByteLimit) : 0
            try handle.seek(toOffset: startOffset)
            guard let rawTail = try handle.readToEnd(), !rawTail.isEmpty else {
                return nil
            }

            let alignedTail: Data
            if startOffset > 0 {
                // Skip the first partial line so seeking mid-file never breaks UTF-8 decoding.
                guard let firstNewline = rawTail.firstIndex(of: 0x0A) else {
                    return nil
                }
                alignedTail = Data(rawTail[rawTail.index(after: firstNewline)...])
            } else {
                alignedTail = rawTail
            }

            guard let lastLineData = lastNonEmptyLineBytes(in: alignedTail),
                  let lastLine = String(data: lastLineData, encoding: .utf8),
                  let lineBytes = lastLine.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineBytes) as? [String: Any] else {
                return nil
            }

            if let rawCreatedAt = object["created_at"] as? String,
               let createdAt = parseISO8601Date(rawCreatedAt),
               createdAt < since.addingTimeInterval(-timestampToleranceSeconds) {
                return nil
            }

            return object
        } catch {
            return nil
        }
    }

    private static func hasNoToolCalls(_ object: [String: Any]) -> Bool {
        let rawToolCalls = object["tool_calls"]
        if rawToolCalls == nil || rawToolCalls is NSNull {
            return true
        }
        if let toolCalls = rawToolCalls as? [Any], toolCalls.isEmpty {
            return true
        }
        return false
    }

    public static func probe(
        runtimeInfo: AgentSessionRuntimeInfo,
        workingSince: Date
    ) async -> WorkingSessionProbeOutcome {
        if let lsAddress = runtimeInfo.lsAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lsAddress.isEmpty {
            let runState = await queryConversationRunState(
                lsAddress: lsAddress,
                csrfToken: runtimeInfo.csrfToken,
                conversationID: runtimeInfo.conversationID
            )
            switch runState {
            case .idle, .cancelling:
                return .interruptedOrIdle
            case .running:
                return .stillWorking
            case .unknown:
                break
            }
        }

        if let path = runtimeInfo.transcriptPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !path.isEmpty {
            return inspectTranscriptTail(atPath: path, workingSince: workingSince)
        }

        return .inconclusive
    }

    private static func postLoopbackJSON(
        lsAddress: String,
        path: String,
        csrfToken: String?,
        payload: [String: Any],
        timeout: TimeInterval
    ) async -> Data? {
        let trimmedAddress = lsAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLoopbackAddress(trimmedAddress) else {
            return nil
        }

        let sanitizedAddress = sanitizeLoopbackAddress(trimmedAddress)
        guard let url = URL(string: "http://\(sanitizedAddress)\(path)"),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        if let token = csrfToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "x-antigravity-csrf-token")
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false

        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private static func parseRunState(from stateObject: [String: Any]?) -> ConversationRunState {
        guard let rawRunState = trimmedNonEmpty(stateObject?["runState"] as? String) else {
            return .unknown
        }
        switch rawRunState {
        case ConversationRunState.running.rawValue:
            return .running
        case ConversationRunState.cancelling.rawValue:
            return .cancelling
        case ConversationRunState.idle.rawValue:
            return .idle
        default:
            return .unknown
        }
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func sanitizeLoopbackAddress(_ trimmedAddress: String) -> String {
        var sanitized = trimmedAddress
        if sanitized.lowercased().hasPrefix("http://") {
            sanitized = String(sanitized.dropFirst("http://".count))
        }
        while sanitized.hasSuffix("/") {
            sanitized.removeLast()
        }
        if sanitized == "::1" {
            return "[::1]"
        }
        return sanitized
    }

    private static func lastNonEmptyLineBytes(in data: Data) -> Data? {
        var end = data.endIndex
        while end > data.startIndex {
            let prev = data.index(before: end)
            let byte = data[prev]
            if byte == 0x0A || byte == 0x0D || byte == 0x20 || byte == 0x09 {
                end = prev
            } else {
                break
            }
        }
        guard end > data.startIndex else {
            return nil
        }

        var start = end
        while start > data.startIndex {
            let prev = data.index(before: start)
            let byte = data[prev]
            if byte == 0x0A || byte == 0x0D {
                break
            }
            start = prev
        }
        return Data(data[start..<end])
    }

    private static func parseISO8601Date(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: trimmed) {
            return parsed
        }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: trimmed)
    }
}
