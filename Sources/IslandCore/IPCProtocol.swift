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

public struct ToolActivityEvent: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Equatable, Sendable {
        case started
        case finished
    }

    public var toolCallID: String
    public var agentID: String
    public var agentName: String
    public var company: AICompany
    public var conversationID: String
    public var toolName: String
    public var preview: String
    public var workingDirectory: String?
    public var agentPID: Int32?
    public var phase: Phase
    public var isCommandTool: Bool
    public var mayRequireApproval: Bool
    public var timestamp: Date

    private enum CodingKeys: String, CodingKey {
        case toolCallID
        case agentID
        case agentName
        case company
        case conversationID
        case toolName
        case preview
        case workingDirectory
        case agentPID
        case phase
        case isCommandTool
        case mayRequireApproval
        case timestamp
    }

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
        phase: Phase,
        isCommandTool: Bool,
        mayRequireApproval: Bool = true,
        timestamp: Date = Date()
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
        self.phase = phase
        self.isCommandTool = isCommandTool
        self.mayRequireApproval = mayRequireApproval
        self.timestamp = timestamp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.toolCallID = try container.decode(String.self, forKey: .toolCallID)
        self.agentID = try container.decode(String.self, forKey: .agentID)
        self.agentName = try container.decode(String.self, forKey: .agentName)
        self.company = try container.decode(AICompany.self, forKey: .company)
        self.conversationID = try container.decode(String.self, forKey: .conversationID)
        self.toolName = try container.decode(String.self, forKey: .toolName)
        self.preview = try container.decode(String.self, forKey: .preview)
        self.workingDirectory = try container.decodeIfPresent(String.self, forKey: .workingDirectory)
        self.agentPID = try container.decodeIfPresent(Int32.self, forKey: .agentPID)
        self.phase = try container.decode(Phase.self, forKey: .phase)
        self.isCommandTool = try container.decode(Bool.self, forKey: .isCommandTool)
        self.mayRequireApproval = try container.decodeIfPresent(Bool.self, forKey: .mayRequireApproval) ?? true
        self.timestamp = try container.decode(Date.self, forKey: .timestamp)
    }
}

public enum IPCPayload: Codable, Equatable, Sendable {
    case agentUpsert(AgentInstance)
    case agentRemove(agentID: String)
    case approvalRequest(ApprovalRequest)
    case approvalResponse(ApprovalResponse)
    case extensionNotice(ExtensionNotice)
    case toolActivity(ToolActivityEvent)
    case sessionRuntimeInfo(AgentSessionRuntimeInfo)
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

    public static var scheduledRemindersConfigPath: String {
        URL(fileURLWithPath: appSupportDirectory, isDirectory: true)
            .appendingPathComponent("scheduled-reminders.json", isDirectory: false)
            .path
    }

    public static var scheduledRemindersStatePath: String {
        URL(fileURLWithPath: appSupportDirectory, isDirectory: true)
            .appendingPathComponent("scheduled-reminders-state.json", isDirectory: false)
            .path
    }
}
