import Foundation
import IslandCore

public enum ConversationRunState: String, Equatable, Sendable {
    case running = "RUN_STATE_RUNNING"
    case cancelling = "RUN_STATE_CANCELLING"
    case idle = "RUN_STATE_IDLE"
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

    public static func parseGetConversationResponse(_ data: Data) -> ConversationRunState {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .unknown
        }

        let stateObject: [String: Any]?
        if let conversation = root["conversation"] as? [String: Any],
           let nestedState = conversation["state"] as? [String: Any] {
            stateObject = nestedState
        } else {
            stateObject = root["state"] as? [String: Any]
        }

        guard let rawRunState = (stateObject?["runState"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawRunState.isEmpty else {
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

    public static func queryConversationRunState(
        lsAddress: String,
        csrfToken: String?,
        conversationID: String,
        timeout: TimeInterval = 1.0
    ) async -> ConversationRunState {
        let trimmedAddress = lsAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedConversationID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLoopbackAddress(trimmedAddress), !trimmedConversationID.isEmpty else {
            return .unknown
        }

        let sanitizedAddress = sanitizeLoopbackAddress(trimmedAddress)
        guard let url = URL(string: "http://\(sanitizedAddress)/product.v1.ConversationService/GetConversation"),
              let body = try? JSONSerialization.data(withJSONObject: ["conversationId": trimmedConversationID]) else {
            return .unknown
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
                return .unknown
            }
            return parseGetConversationResponse(data)
        } catch {
            return .unknown
        }
    }

    public static func inspectTranscriptTail(
        atPath path: String,
        workingSince: Date
    ) -> WorkingSessionProbeOutcome {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty,
              let handle = FileHandle(forReadingAtPath: trimmedPath) else {
            return .inconclusive
        }
        defer { try? handle.close() }

        let fileSize: UInt64
        let rawTail: Data
        do {
            fileSize = try handle.seekToEnd()
            guard fileSize > 0 else {
                return .inconclusive
            }
            let startOffset = fileSize > tailByteLimit ? (fileSize - tailByteLimit) : 0
            try handle.seek(toOffset: startOffset)
            rawTail = (try handle.readToEnd()) ?? Data()
            guard !rawTail.isEmpty else {
                return .inconclusive
            }

            let alignedTail: Data
            if startOffset > 0 {
                // Skip the first partial line so seeking mid-file never breaks UTF-8 decoding.
                guard let firstNewline = rawTail.firstIndex(of: 0x0A) else {
                    return .inconclusive
                }
                alignedTail = Data(rawTail[rawTail.index(after: firstNewline)...])
            } else {
                alignedTail = rawTail
            }

            guard let lastLineData = lastNonEmptyLineBytes(in: alignedTail) else {
                return .inconclusive
            }
            guard let lastLine = String(data: lastLineData, encoding: .utf8) else {
                return .inconclusive
            }
            guard let lineBytes = lastLine.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineBytes) as? [String: Any] else {
                return .inconclusive
            }

            if let rawCreatedAt = object["created_at"] as? String,
               let createdAt = parseISO8601Date(rawCreatedAt),
               createdAt < workingSince.addingTimeInterval(-timestampToleranceSeconds) {
                return .inconclusive
            }

            let status = (object["status"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            let type = (object["type"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()

            if let status, interruptedStatuses.contains(status) {
                return .interruptedOrIdle
            }

            if type == "PLANNER_RESPONSE", status == "DONE" {
                let rawToolCalls = object["tool_calls"]
                if rawToolCalls == nil || rawToolCalls is NSNull {
                    return .interruptedOrIdle
                }
                if let toolCalls = rawToolCalls as? [Any], toolCalls.isEmpty {
                    return .interruptedOrIdle
                }
                return .inconclusive
            }

            return .inconclusive
        } catch {
            return .inconclusive
        }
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
