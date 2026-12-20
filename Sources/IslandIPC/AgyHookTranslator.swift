import Foundation
import IslandCore

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public var stringValue: String? {
        if case .string(let value) = self {
            return value
        }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

public struct AgyToolCall: Codable, Equatable, Sendable {
    public var id: String?
    public var name: String?
    public var args: [String: JSONValue]?

    public init(
        id: String? = nil,
        name: String? = nil,
        args: [String: JSONValue]? = nil
    ) {
        self.id = id
        self.name = name
        self.args = args
    }
}

public struct AgyHookInput: Codable, Equatable, Sendable {
    public var conversationId: String?
    public var workspacePaths: [String]?
    public var transcriptPath: String?
    public var artifactDirectoryPath: String?
    public var modelName: String?
    public var lastUserInput: String?
    public var hookEventName: String?
    public var cwd: String?
    public var toolCall: AgyToolCall?
    public var stepIdx: Int?
    public var error: String?
    public var invocationNum: Int?
    public var terminationReason: String?
    public var fullyIdle: Bool?

    public init(
        conversationId: String? = nil,
        workspacePaths: [String]? = nil,
        transcriptPath: String? = nil,
        artifactDirectoryPath: String? = nil,
        modelName: String? = nil,
        lastUserInput: String? = nil,
        hookEventName: String? = nil,
        cwd: String? = nil,
        toolCall: AgyToolCall? = nil,
        stepIdx: Int? = nil,
        error: String? = nil,
        invocationNum: Int? = nil,
        terminationReason: String? = nil,
        fullyIdle: Bool? = nil
    ) {
        self.conversationId = conversationId
        self.workspacePaths = workspacePaths
        self.transcriptPath = transcriptPath
        self.artifactDirectoryPath = artifactDirectoryPath
        self.modelName = modelName
        self.lastUserInput = lastUserInput
        self.hookEventName = hookEventName
        self.cwd = cwd
        self.toolCall = toolCall
        self.stepIdx = stepIdx
        self.error = error
        self.invocationNum = invocationNum
        self.terminationReason = terminationReason
        self.fullyIdle = fullyIdle
    }
}

public enum AgyHookEvent: String, CaseIterable, Sendable {
    case SessionStart
    case PreInvocation
    case PreToolUse
    case PostToolUse
    case PostInvocation
    case Stop
}

public enum AgyHookTranslator {
    private struct PreToolUseOutput: Encodable {
        let decision: String
        let reason: String?
        let permissionOverrides: [String]?
    }

    private static let previewKeys = ["CommandLine", "command", "Path", "path", "TargetFile"]

    public static func decodeInput(from data: Data) throws -> AgyHookInput {
        try JSONDecoder().decode(AgyHookInput.self, from: data)
    }

    public static func extractCommandPreview(toolCall: AgyToolCall?) -> String {
        guard let toolCall else {
            return ""
        }
        if let args = toolCall.args {
            for key in previewKeys {
                if let raw = args[key]?.stringValue {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        return trimmed
                    }
                }
            }
            if !args.isEmpty {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                if let encoded = try? encoder.encode(args),
                   let json = String(data: encoded, encoding: .utf8),
                   !json.isEmpty {
                    return truncate(json, limit: 400)
                }
            }
        }
        return toolCall.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public static func requiresInteractiveApproval(input: AgyHookInput) -> Bool {
        guard let toolCall = input.toolCall else {
            return false
        }
        if toolCall.args?["BypassSandbox"] == .bool(true) {
            return true
        }
        guard let toolName = nonEmpty(toolCall.name) else {
            return false
        }
        let preview = extractCommandPreview(toolCall: toolCall)
        let risk = ApprovalRiskClassifier.classify(toolName: toolName, commandPreview: preview)
        return risk == .externalPush || risk == .destructive
    }

    public static func makeAgentInstance(
        from input: AgyHookInput,
        event: AgyHookEvent,
        now: Date = Date()
    ) -> AgentInstance {
        let conversationID = nonEmpty(input.conversationId) ?? "default"
        let workspacePath = firstNonEmpty(input.workspacePaths) ?? nonEmpty(input.cwd)
        let status: AgentRunStatus
        switch event {
        case .SessionStart:
            status = .active
        case .PreInvocation:
            status = .thinking
        case .PreToolUse:
            status = requiresInteractiveApproval(input: input) ? .waitingApproval : .running
        case .PostToolUse:
            status = .running
        case .PostInvocation:
            status = .running
        case .Stop:
            status = isStopError(input) ? .error : .completed
        }

        let subtitle = makeSubtitle(from: input, event: event, workspacePath: workspacePath)

        return AgentInstance(
            id: "agy:\(conversationID)",
            name: "agy CLI",
            company: .google,
            source: .agyCLI,
            status: status,
            subtitle: subtitle,
            workspacePath: workspacePath,
            lastUpdated: now,
            isDeepIntegrated: true,
            quickActionLabel: "聚焦终端"
        )
    }

    public static func makeApprovalRequest(
        from input: AgyHookInput,
        timeoutSeconds: Int = 115,
        now: Date = Date()
    ) -> ApprovalRequest? {
        guard let toolCall = input.toolCall,
              let toolName = nonEmpty(toolCall.name) else {
            return nil
        }
        let conversationID = nonEmpty(input.conversationId) ?? "default"
        let extractedPreview = extractCommandPreview(toolCall: toolCall)
        let commandPreview = extractedPreview.isEmpty ? toolName : extractedPreview
        let requestID = nonEmpty(toolCall.id) ?? UUID().uuidString
        let workingDirectory = nonEmpty(input.cwd) ?? firstNonEmpty(input.workspacePaths)
        let reason = nonEmpty(input.lastUserInput).map { truncate($0, limit: 160) }

        return ApprovalRequest(
            id: requestID,
            agentID: "agy:\(conversationID)",
            agentName: "agy CLI",
            company: .google,
            conversationID: conversationID,
            toolName: toolName,
            commandPreview: commandPreview,
            workingDirectory: workingDirectory,
            reason: reason,
            riskLevel: nil,
            createdAt: now,
            timeoutSeconds: timeoutSeconds
        )
    }

    public static func makeCompletionNotice(
        from input: AgyHookInput,
        now: Date = Date()
    ) -> ExtensionNotice? {
        if normalizedTerminationReason(input) == "USER_CANCELED" {
            return nil
        }
        if input.fullyIdle == false && normalizedTerminationReason(input) != "ERROR" {
            return nil
        }

        let conversationID = nonEmpty(input.conversationId) ?? "default"
        let agentID = "agy:\(conversationID)"
        let noticeID = "completion:\(agentID)"
        let isError = isStopError(input)
        let workspacePath = nonEmpty(input.cwd) ?? firstNonEmpty(input.workspacePaths)
        let folder: String? = workspacePath.flatMap { path in
            let last = URL(fileURLWithPath: path).lastPathComponent
            return (last.isEmpty || last == "/") ? nil : last
        }

        let rawDetail = isError ? nonEmpty(input.error) : nonEmpty(input.lastUserInput)
        let detail = rawDetail.map { collapseWhitespaceAndTruncate($0, limit: 80) }

        let body: String
        switch (folder, detail) {
        case let (folder?, detail?):
            body = "\(folder) · \(detail)"
        case let (folder?, nil):
            body = isError ? "\(folder) 执行异常" : "\(folder) 已完成本轮任务"
        case let (nil, detail?):
            body = detail
        case (nil, nil):
            body = isError ? "执行异常" : "已完成本轮任务"
        }

        return ExtensionNotice(
            id: noticeID,
            source: "agy CLI",
            title: isError ? "agy CLI 执行异常" : "agy CLI 已完成任务",
            body: body,
            badgeText: isError ? "执行异常" : "任务完成",
            company: .google,
            priority: isError ? .urgent : .high,
            style: isError ? .error : .completion,
            autoExpand: true,
            createdAt: now,
            actionLabel: "聚焦终端",
            actionPayload: "focus-agent:\(agentID)"
        )
    }

    public static func encodePreToolUseOutput(for response: ApprovalResponse) throws -> Data {
        let output: PreToolUseOutput
        switch response.decision {
        case .deny:
            let reason = nonEmpty(response.reason) ?? "Denied via AI Dynamic Island"
            output = PreToolUseOutput(
                decision: "deny",
                reason: reason,
                permissionOverrides: nil
            )
        case .allowOnce:
            output = PreToolUseOutput(
                decision: "allow",
                reason: nil,
                permissionOverrides: nil
            )
        case .allowSimilar:
            let overrides = response.permissionOverrides
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            output = PreToolUseOutput(
                decision: "allow",
                reason: nil,
                permissionOverrides: overrides.isEmpty ? nil : overrides
            )
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(output)
        data.append(0x0A)
        return data
    }

    public static func encodePassThroughOutput() -> Data {
        Data("{}\n".utf8)
    }

    private static func makeSubtitle(
        from input: AgyHookInput,
        event: AgyHookEvent,
        workspacePath: String?
    ) -> String {
        switch event {
        case .SessionStart:
            if let workspacePath {
                return URL(fileURLWithPath: workspacePath).lastPathComponent
            }
            return "会话已启动"
        case .PreInvocation:
            if let lastInput = nonEmpty(input.lastUserInput) {
                return truncate(lastInput, limit: 80)
            }
            return "正在规划下一步"
        case .PreToolUse:
            if let toolCall = input.toolCall, let toolName = nonEmpty(toolCall.name) {
                let preview = extractCommandPreview(toolCall: toolCall)
                if !preview.isEmpty, preview != toolName {
                    return "\(toolName): \(truncate(preview, limit: 64))"
                }
                return toolName
            }
            return "等待工具审批"
        case .PostToolUse:
            if let error = nonEmpty(input.error) {
                return "工具错误: \(truncate(error, limit: 64))"
            }
            if let toolName = nonEmpty(input.toolCall?.name) {
                return "已完成 \(toolName)"
            }
            return "工具执行完成"
        case .PostInvocation:
            if let num = input.invocationNum {
                return "第 \(num) 轮调用完成"
            }
            return "调用已完成"
        case .Stop:
            if let reason = nonEmpty(input.terminationReason) {
                return truncate(reason, limit: 80)
            }
            return "会话已结束"
        }
    }

    private static func normalizedTerminationReason(_ input: AgyHookInput) -> String? {
        nonEmpty(input.terminationReason)?.uppercased()
    }

    private static func isStopError(_ input: AgyHookInput) -> Bool {
        normalizedTerminationReason(input) == "ERROR" || nonEmpty(input.error) != nil
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func firstNonEmpty(_ values: [String]?) -> String? {
        guard let values else { return nil }
        for value in values {
            if let cleaned = nonEmpty(value) {
                return cleaned
            }
        }
        return nil
    }

    private static func collapseWhitespaceAndTruncate(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        let index = collapsed.index(collapsed.startIndex, offsetBy: limit)
        return String(collapsed[..<index]) + "..."
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        guard singleLine.count > limit else { return singleLine }
        let index = singleLine.index(singleLine.startIndex, offsetBy: limit)
        return String(singleLine[..<index]) + "..."
    }
}
