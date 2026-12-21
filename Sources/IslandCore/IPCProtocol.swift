import Foundation

public struct IPCEnvelope: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    public var messageID: String
    public var timestamp: Date
    public var payload: IPCPayload

    public init(
        protocolVersion: Int = 1,
        messageID: String = UUID().uuidString,
        timestamp: Date = Date(),
        payload: IPCPayload
    ) {
        self.protocolVersion = protocolVersion
        self.messageID = messageID
        self.timestamp = timestamp
        self.payload = payload
    }
}

public enum IPCPayload: Codable, Equatable, Sendable {
    case agentUpsert(AgentInstance)
    case agentRemove(agentID: String)
    case approvalRequest(ApprovalRequest)
    case approvalResponse(ApprovalResponse)
    case extensionNotice(ExtensionNotice)
    case ping
    case pong(serverVersion: String)
}

public enum IPCJSONCodec {
    public static func encodeLine(_ envelope: IPCEnvelope) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            try container.encode(style.format(date))
        }
        var data = try encoder.encode(envelope)
        data.append(0x0A)
        return data
    }

    public static func decodeLine(_ data: Data) throws -> IPCEnvelope {
        let trimmed = trimLineTerminators(data)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            if let date = try? fractionalStyle.parse(raw) {
                return date
            }
            let standardStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
            if let date = try? standardStyle.parse(raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date string: \(raw)"
            )
        }
        return try decoder.decode(IPCEnvelope.self, from: trimmed)
    }

    private static func trimLineTerminators(_ data: Data) -> Data {
        var end = data.endIndex
        while end > data.startIndex {
            let byte = data[data.index(before: end)]
            if byte == 0x0A || byte == 0x0D || byte == 0x20 || byte == 0x09 {
                end = data.index(before: end)
            } else {
                break
            }
        }
        var start = data.startIndex
        while start < end {
            let byte = data[start]
            if byte == 0x20 || byte == 0x09 {
                start = data.index(after: start)
            } else {
                break
            }
        }
        return data[start..<end]
    }
}

public enum IslandPaths {
    public static var appSupportDirectory: String {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/AIDynamicIsland", isDirectory: true)
            .path
    }

    public static var defaultSocketPath: String {
        URL(fileURLWithPath: appSupportDirectory, isDirectory: true)
            .appendingPathComponent("island.sock", isDirectory: false)
            .path
    }

    public static var pendingTasksFilePath: String {
        URL(fileURLWithPath: appSupportDirectory, isDirectory: true)
            .appendingPathComponent("pending-tasks.json", isDirectory: false)
            .path
    }
}
