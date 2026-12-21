import Foundation

public enum IslandCoreModule {
    public static let version = "0.1.0"
}

public enum AICompany: Hashable, Codable, Sendable {
    case google
    case openai
    case anthropic
    case ollama
    case custom(String)

    public var key: String {
        switch self {
        case .google:
            return "google"
        case .openai:
            return "openai"
        case .anthropic:
            return "anthropic"
        case .ollama:
            return "ollama"
        case .custom(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return trimmed.isEmpty ? "custom" : "custom:\(trimmed)"
        }
    }

    public var displayName: String {
        switch self {
        case .google:
            return "Google"
        case .openai:
            return "OpenAI"
        case .anthropic:
            return "Anthropic"
        case .ollama:
            return "Ollama"
        case .custom(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Custom" : trimmed
        }
    }

    public var sortPriority: Int {
        switch self {
        case .google:
            return 0
        case .openai:
            return 1
        case .anthropic:
            return 2
        case .ollama:
            return 3
        case .custom:
            return 4
        }
    }
}

public enum AgentRunStatus: String, Hashable, Codable, Sendable {
    case running
    case thinking
    case waitingApproval
    case active
    case idle
    case completed
    case error

    public var isLiveRunning: Bool {
        switch self {
        case .running, .thinking, .waitingApproval, .active:
            return true
        case .idle, .completed, .error:
            return false
        }
    }

    public var isWorking: Bool {
        switch self {
        case .running, .thinking:
            return true
        case .waitingApproval, .active, .idle, .completed, .error:
            return false
        }
    }

    public var badgeLabel: String {
        switch self {
        case .running, .thinking:
            return "working"
        case .waitingApproval:
            return "等待审批"
        case .active:
            return "活跃"
        case .idle:
            return "空闲"
        case .completed:
            return "已完成"
        case .error:
            return "异常"
        }
    }

    public var localizedLabel: String {
        switch self {
        case .running:
            return "运行中"
        case .thinking:
            return "思考中"
        case .waitingApproval:
            return "等待审批"
        case .active:
            return "活跃"
        case .idle:
            return "空闲"
        case .completed:
            return "已完成"
        case .error:
            return "异常"
        }
    }
}

public enum AgentSourceKind: Hashable, Codable, Sendable {
    case agyCLI
    case macApp
    case cliProcess
    case externalPlugin(String)
}

public struct AgentInstance: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var company: AICompany
    public var source: AgentSourceKind
    public var status: AgentRunStatus
    public var subtitle: String
    public var workspacePath: String?
    public var processIdentifier: Int32?
    public var bundleIdentifier: String?
    public var lastUpdated: Date
    public var isDeepIntegrated: Bool
    public var quickActionLabel: String

    public init(
        id: String,
        name: String,
        company: AICompany,
        source: AgentSourceKind,
        status: AgentRunStatus,
        subtitle: String,
        workspacePath: String? = nil,
        processIdentifier: Int32? = nil,
        bundleIdentifier: String? = nil,
        lastUpdated: Date = Date(),
        isDeepIntegrated: Bool = false,
        quickActionLabel: String = "打开"
    ) {
        self.id = id
        self.name = name
        self.company = company
        self.source = source
        self.status = status
        self.subtitle = subtitle
        self.workspacePath = workspacePath
        self.processIdentifier = processIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.lastUpdated = lastUpdated
        self.isDeepIntegrated = isDeepIntegrated
        self.quickActionLabel = quickActionLabel
    }
}

public enum ApprovalRiskLevel: String, Hashable, Codable, Sendable {
    case normal
    case fileWrite
    case shellCommand
    case externalPush
    case destructive

    public var localizedBadge: String {
        switch self {
        case .normal:
            return "常规操作"
        case .fileWrite:
            return "文件写入"
        case .shellCommand:
            return "命令执行"
        case .externalPush:
            return "外部推送"
        case .destructive:
            return "高风险"
        }
    }
}

public enum ApprovalRiskClassifier {
    private static let commandBoundaryPrefix = #"(?:^|[;&|]\s*|\$\(\s*)"#

    private static let destructiveCommandPatterns: [String] = [
        commandBoundaryPrefix + #"sudo(?:\s|$)"#,
        commandBoundaryPrefix + #"rm\s+(?:-[a-zA-Z]*[rf][a-zA-Z]*|--recursive)(?:\s|$)"#,
        commandBoundaryPrefix + #"mkfs(?:\.\S+)?(?:\s|$)"#,
        commandBoundaryPrefix + #"dd\s+if="#,
        commandBoundaryPrefix + #"shutdown(?:\s|$)"#,
        commandBoundaryPrefix + #"reboot(?:\s|$)"#,
        commandBoundaryPrefix + #"halt(?:\s|$)"#,
        commandBoundaryPrefix + #"diskutil\s+erase"#,
        commandBoundaryPrefix + #"chmod\s+-R\s+777(?:\s|$)"#,
        commandBoundaryPrefix + #"chown\s+-R(?:\s|$)"#,
        commandBoundaryPrefix + #"git\s+(?:-C\s+\S+\s+)?reset\s+--hard(?:\s|$)"#,
        commandBoundaryPrefix + #"git\s+(?:-C\s+\S+\s+)?clean\s+-[a-zA-Z]*f"#,
        commandBoundaryPrefix + #"git\s+(?:-C\s+\S+\s+)?push\b.*(?:--force(?:-with-lease)?|-f(?:\s|$))"#,
        #"\bdrop\s+(?:table|database)\b"#,
        #"\btruncate\s+table\b"#
    ]

    private static let externalPushCommandPatterns: [String] = [
        commandBoundaryPrefix + #"git\s+(?:-C\s+\S+\s+)?push\b"#,
        commandBoundaryPrefix + #"gh\s+(?:pr\s+(?:create|merge)|release\s+create)\b"#,
        commandBoundaryPrefix + #"curl(?:\s|$)"#,
        commandBoundaryPrefix + #"wget(?:\s|$)"#,
        commandBoundaryPrefix + #"scp(?:\s|$)"#,
        commandBoundaryPrefix + #"rsync(?:\s|$)"#,
        commandBoundaryPrefix + #"sftp(?:\s|$)"#,
        commandBoundaryPrefix + #"npm\s+publish\b"#,
        commandBoundaryPrefix + #"cargo\s+publish\b"#,
        commandBoundaryPrefix + #"twine\s+upload\b"#,
        commandBoundaryPrefix + #"docker\s+push\b"#,
        commandBoundaryPrefix + #"pod\s+trunk\s+push\b"#
    ]

    private static let commandTools: Set<String> = [
        "run_command",
        "run_shell_command",
        "execute_command",
        "shell",
        "bash",
        "sh",
        "zsh",
        "exec",
        "terminal",
        "command",
        "run_script"
    ]

    private static let destructiveTools: Set<String> = [
        "delete_file",
        "remove_file",
        "delete_directory",
        "remove_directory",
        "truncate_file"
    ]

    private static let fileWriteTools: Set<String> = [
        "write_file",
        "edit_file",
        "create_file",
        "append_file",
        "patch_file",
        "apply_patch",
        "write_to_file",
        "replace_file_content",
        "multi_replace_file_content",
        "multi_edit",
        "move_file",
        "rename_file"
    ]

    public static func classify(toolName: String, commandPreview: String) -> ApprovalRiskLevel {
        let normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedCommand = commandPreview.trimmingCharacters(in: .whitespacesAndNewlines)

        if destructiveTools.contains(normalizedTool)
            || matchesAny(normalizedCommand, patterns: destructiveCommandPatterns) {
            return .destructive
        }

        if matchesAny(normalizedCommand, patterns: externalPushCommandPatterns)
            || normalizedTool.contains("push")
            || normalizedTool.contains("deploy")
            || normalizedTool.contains("publish")
            || normalizedTool.contains("upload") {
            return .externalPush
        }

        if fileWriteTools.contains(normalizedTool)
            || normalizedTool.contains("write")
            || normalizedTool.contains("edit")
            || normalizedTool.contains("patch") {
            return .fileWrite
        }

        if isCommandTool(normalizedTool) {
            return .shellCommand
        }

        return .normal
    }

    static func isCommandTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return commandTools.contains(normalized)
    }

    private static func matchesAny(_ text: String, patterns: [String]) -> Bool {
        guard !text.isEmpty else { return false }
        for pattern in patterns {
            if text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        }
        return false
    }
}

public struct ApprovalRequest: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var agentID: String
    public var agentName: String
    public var company: AICompany
    public var conversationID: String
    public var toolName: String
    public var commandPreview: String
    public var workingDirectory: String?
    public var reason: String?
    public var riskLevel: ApprovalRiskLevel
    public var createdAt: Date
    public var timeoutSeconds: Int

    public init(
        id: String,
        agentID: String,
        agentName: String,
        company: AICompany,
        conversationID: String,
        toolName: String,
        commandPreview: String,
        workingDirectory: String? = nil,
        reason: String? = nil,
        riskLevel: ApprovalRiskLevel? = nil,
        createdAt: Date = Date(),
        timeoutSeconds: Int = 120
    ) {
        self.id = id
        self.agentID = agentID
        self.agentName = agentName
        self.company = company
        self.conversationID = conversationID
        self.toolName = toolName
        self.commandPreview = commandPreview
        self.workingDirectory = workingDirectory
        self.reason = reason
        self.riskLevel = riskLevel ?? ApprovalRiskClassifier.classify(
            toolName: toolName,
            commandPreview: commandPreview
        )
        self.createdAt = createdAt
        self.timeoutSeconds = timeoutSeconds
    }

    public var expiresAt: Date {
        createdAt.addingTimeInterval(TimeInterval(max(1, timeoutSeconds)))
    }

    public func remainingSeconds(at now: Date = Date()) -> Int {
        max(0, Int(ceil(expiresAt.timeIntervalSince(now))))
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        now >= expiresAt
    }
}

public enum RetainedApprovalReason: String, Hashable, Codable, Sendable {
    case timedOut
    case clientDisconnected
    case appRestarted

    public var localizedLabel: String {
        switch self {
        case .timedOut:
            return "等待超时 · 已交回终端"
        case .clientDisconnected:
            return "终端连接已断开"
        case .appRestarted:
            return "上次退出前未处理"
        }
    }

    public var shortBadge: String {
        switch self {
        case .timedOut:
            return "超时保留"
        case .clientDisconnected:
            return "离线保留"
        case .appRestarted:
            return "重启保留"
        }
    }
}

public struct RetainedApprovalTask: Identifiable, Hashable, Codable, Sendable {
    public var id: String { request.id }
    public var request: ApprovalRequest
    public var retainedAt: Date
    public var reason: RetainedApprovalReason
    public var policyPreApproved: Bool

    public init(
        request: ApprovalRequest,
        retainedAt: Date = Date(),
        reason: RetainedApprovalReason,
        policyPreApproved: Bool = false
    ) {
        self.request = request
        self.retainedAt = retainedAt
        self.reason = reason
        self.policyPreApproved = policyPreApproved
    }
}

public enum ApprovalDecisionKind: String, Hashable, Codable, Sendable {
    case deny
    case allowOnce
    case allowSimilar
}

public struct ApprovalResponse: Hashable, Codable, Sendable {
    public var requestID: String
    public var decision: ApprovalDecisionKind
    public var reason: String?
    public var permissionOverrides: [String]
    public var decidedAt: Date

    public init(
        requestID: String,
        decision: ApprovalDecisionKind,
        reason: String? = nil,
        permissionOverrides: [String] = [],
        decidedAt: Date = Date()
    ) {
        self.requestID = requestID
        self.decision = decision
        self.reason = reason
        self.permissionOverrides = permissionOverrides
        self.decidedAt = decidedAt
    }
}

public enum NoticePriority: String, Hashable, Codable, Sendable {
    case normal
    case high
    case urgent
}

public enum NoticeStyle: String, Hashable, Codable, Sendable {
    case info
    case completion
    case warning
    case error
}

public struct ExtensionNotice: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var source: String
    public var title: String
    public var body: String
    public var badgeText: String?
    public var company: AICompany
    public var priority: NoticePriority
    public var style: NoticeStyle
    public var autoExpand: Bool
    public var createdAt: Date
    public var actionLabel: String?
    public var actionPayload: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case source
        case title
        case body
        case badgeText
        case company
        case priority
        case style
        case autoExpand
        case createdAt
        case actionLabel
        case actionPayload
    }

    public init(
        id: String,
        source: String,
        title: String,
        body: String,
        badgeText: String? = nil,
        company: AICompany,
        priority: NoticePriority = .normal,
        style: NoticeStyle = .info,
        autoExpand: Bool = false,
        createdAt: Date = Date(),
        actionLabel: String? = nil,
        actionPayload: String? = nil
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.body = body
        self.badgeText = badgeText
        self.company = company
        self.priority = priority
        self.style = style
        self.autoExpand = autoExpand
        self.createdAt = createdAt
        self.actionLabel = actionLabel
        self.actionPayload = actionPayload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.source = try container.decode(String.self, forKey: .source)
        self.title = try container.decode(String.self, forKey: .title)
        self.body = try container.decode(String.self, forKey: .body)
        self.badgeText = try container.decodeIfPresent(String.self, forKey: .badgeText)
        self.company = try container.decode(AICompany.self, forKey: .company)
        self.priority = try container.decode(NoticePriority.self, forKey: .priority)
        self.style = try container.decodeIfPresent(NoticeStyle.self, forKey: .style) ?? .info
        self.autoExpand = try container.decode(Bool.self, forKey: .autoExpand)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.actionLabel = try container.decodeIfPresent(String.self, forKey: .actionLabel)
        self.actionPayload = try container.decodeIfPresent(String.self, forKey: .actionPayload)
    }
}

public enum DockTab: String, CaseIterable, Hashable, Codable, Sendable {
    case running
    case translate
    case unhandled

    public var localizedTitle: String {
        switch self {
        case .running:
            return "运行中"
        case .translate:
            return "实时翻译"
        case .unhandled:
            return "未处理"
        }
    }
}

public struct ConfirmationBanner: Hashable, Sendable {
    public var title: String
    public var subtitle: String
    public var isApproved: Bool

    public init(title: String, subtitle: String, isApproved: Bool) {
        self.title = title
        self.subtitle = subtitle
        self.isApproved = isApproved
    }
}

public enum IslandPresentationMode: Equatable, Sendable {
    case collapsed
    case alertPeek(ApprovalRequest)
    case expanded(DockTab)
    case approval(ApprovalRequest)
    case confirmation(ConfirmationBanner)
    case extensionAlert(ExtensionNotice)
}
