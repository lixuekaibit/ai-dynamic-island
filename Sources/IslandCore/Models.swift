import Foundation

public enum IslandCoreModule {
    public static let version = "0.1.0"
}

public enum CLIExecutableNameNormalizer {
    private static let selfUpdateSuffixPattern = #"(?:\.\d+)?\.(?:old|bak|tmp)(?:\.\d+)?$"#

    public static func normalize(_ rawExecutableName: String) -> String {
        let trimmed = rawExecutableName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let baseName: String
        if trimmed.contains("/") {
            baseName = (trimmed as NSString).lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            baseName = trimmed
        }

        let lowered = baseName.lowercased()
        guard let suffixRange = lowered.range(of: selfUpdateSuffixPattern, options: .regularExpression) else {
            return lowered
        }

        var stripped = lowered
        stripped.removeSubrange(suffixRange)
        if stripped.hasPrefix(".") {
            stripped = String(stripped.drop { $0 == "." })
        }

        return stripped.isEmpty ? lowered : stripped
    }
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

public struct TerminalSessionInfo: Hashable, Codable, Sendable {
    public var terminalApp: String?
    public var terminalID: String?
    public var multiplexer: String?
    public var multiplexerSession: String?
    public var tabName: String?
    public var paneID: String?
    public var paneTitle: String?
    public var tty: String?
    public var isSplitPane: Bool
    public var programTitle: String?
    public var programState: String?

    public init(
        terminalApp: String? = nil,
        terminalID: String? = nil,
        multiplexer: String? = nil,
        multiplexerSession: String? = nil,
        tabName: String? = nil,
        paneID: String? = nil,
        paneTitle: String? = nil,
        tty: String? = nil,
        isSplitPane: Bool = false,
        programTitle: String? = nil,
        programState: String? = nil
    ) {
        self.terminalApp = terminalApp
        self.terminalID = terminalID
        self.multiplexer = multiplexer
        self.multiplexerSession = multiplexerSession
        self.tabName = tabName
        self.paneID = paneID
        self.paneTitle = paneTitle
        self.tty = tty
        self.isSplitPane = isSplitPane
        self.programTitle = programTitle
        self.programState = programState
    }

    public static func fromEnvironment(
        _ environment: [String: String],
        tty: String? = nil
    ) -> TerminalSessionInfo? {
        var terminalApp = resolveTerminalApp(from: environment)
        var terminalID = nonEmpty(environment["GHOSTTY_SURFACE_ID"])
            ?? nonEmpty(environment["TERM_SESSION_ID"])
            ?? nonEmpty(environment["WARP_SESSION_ID"])
        var multiplexer: String?
        var multiplexerSession: String?
        var paneID: String?
        var isSplitPane = false

        let ternPaneID = nonEmpty(environment["TERN_PANE"])
        let hasTernSocketOrExe = nonEmpty(environment["TERN_PANE_SOCKET"]) != nil
            || nonEmpty(environment["TERN_DAEMON_SOCKET"]) != nil
            || nonEmpty(environment["TERN_EXE"]) != nil

        if ternPaneID != nil || (terminalApp == "Tern" && hasTernSocketOrExe) {
            terminalApp = "Tern"
            multiplexer = "Tern"
            paneID = ternPaneID
            multiplexerSession = nonEmpty(environment["TERN_WINDOW_KEY"])
            isSplitPane = (paneID != nil)
        }

        let zellijPaneID = nonEmpty(environment["ZELLIJ_PANE_ID"])
        let zellijSession = nonEmpty(environment["ZELLIJ_SESSION_NAME"])
            ?? nonEmpty(environment["ZELLIJ_SESSION_ID"])
        let zellijMarker = nonEmpty(environment["ZELLIJ"])

        if multiplexer == nil {
            if let zellijPaneID {
                multiplexer = "Zellij"
                multiplexerSession = zellijSession
                paneID = zellijPaneID
                isSplitPane = true
            } else if zellijSession != nil || zellijMarker != nil {
                multiplexer = "Zellij"
                multiplexerSession = zellijSession
            }
        }

        let tmuxPaneID = nonEmpty(environment["TMUX_PANE"])
        let tmuxSession = extractTmuxSession(from: environment["TMUX"])
        let tmuxMarker = nonEmpty(environment["TMUX"])
        if multiplexer == nil {
            if let tmuxPaneID {
                multiplexer = "tmux"
                multiplexerSession = tmuxSession
                paneID = tmuxPaneID
                isSplitPane = true
            } else if tmuxMarker != nil {
                multiplexer = "tmux"
                multiplexerSession = tmuxSession
            }
        }

        if let rawITerm = nonEmpty(environment["ITERM_SESSION_ID"]) {
            if let colonIndex = rawITerm.firstIndex(of: ":") {
                let prefix = nonEmpty(String(rawITerm[..<colonIndex]))
                let uuid = nonEmpty(String(rawITerm[rawITerm.index(after: colonIndex)...]))
                if let prefix, multiplexer == nil {
                    paneID = prefix
                    isSplitPane = prefix.range(of: #"p[1-9]\d*"#, options: .regularExpression) != nil
                }
                if terminalID == nil, let uuid {
                    terminalID = uuid
                }
            } else if terminalID == nil {
                terminalID = rawITerm
            }
        }

        if multiplexer == nil, paneID == nil {
            if let wezPane = nonEmpty(environment["WEZTERM_PANE"]) {
                paneID = wezPane
                isSplitPane = true
            } else if let kittyWindow = nonEmpty(environment["KITTY_WINDOW_ID"]) {
                paneID = kittyWindow
                isSplitPane = true
            }
        }

        if terminalApp == nil, let rawTermProgram = nonEmpty(environment["TERM_PROGRAM"]) {
            let lowered = rawTermProgram.lowercased()
            if lowered != "tmux" && lowered != "zellij" && lowered != "screen" {
                terminalApp = rawTermProgram
            }
        }

        let cleanTTY = cleanedTTY(tty)

        guard terminalApp != nil
            || terminalID != nil
            || multiplexer != nil
            || multiplexerSession != nil
            || paneID != nil
            || cleanTTY != nil else {
            return nil
        }

        return TerminalSessionInfo(
            terminalApp: terminalApp,
            terminalID: terminalID,
            multiplexer: multiplexer,
            multiplexerSession: multiplexerSession,
            tabName: nil,
            paneID: paneID,
            paneTitle: nil,
            tty: cleanTTY,
            isSplitPane: isSplitPane
        )
    }

    public var displayBadge: String? {
        if let title = Self.nonEmpty(paneTitle) {
            return title
        }
        if let pane = Self.nonEmpty(paneID) {
            let mux = Self.nonEmpty(multiplexer)?.lowercased()
            if mux == "tern" {
                return "Tern #\(pane)"
            }
            if mux == "tmux" {
                return "tmux \(pane)"
            }
            if mux == "zellij" {
                return "分屏 #\(pane)"
            }
            let loweredPane = pane.lowercased()
            if loweredPane.hasPrefix("w") && loweredPane.contains("p") {
                return pane
            }
            if let app = Self.nonEmpty(terminalApp) {
                return "\(app) #\(pane)"
            }
            return "分屏 #\(pane)"
        }
        if let termID = Self.nonEmpty(terminalID) {
            let shortID = Self.shortenedTerminalID(termID)
            if let app = Self.nonEmpty(terminalApp) {
                return "\(app) · \(shortID)"
            }
            return "终端 \(shortID)"
        }
        if let cleanTTY = Self.cleanedTTY(tty) {
            if let app = Self.nonEmpty(terminalApp) {
                return "\(app) · \(cleanTTY)"
            }
            return cleanTTY
        }
        return nil
    }

    public var usesSplitIcon: Bool {
        isSplitPane || Self.nonEmpty(paneTitle) != nil || Self.nonEmpty(paneID) != nil
    }

    public var detailTooltip: String {
        var parts: [String] = []
        if let title = Self.nonEmpty(paneTitle) {
            parts.append("分屏: \(title)")
        }
        if let tab = Self.nonEmpty(tabName) {
            parts.append("标签: \(tab)")
        }
        if let pane = Self.nonEmpty(paneID) {
            parts.append("分屏 ID: \(pane)")
        }
        let mux = Self.nonEmpty(multiplexer)
        let session = Self.nonEmpty(multiplexerSession)
        if let mux, let session {
            parts.append("\(mux): \(session)")
        } else if let mux {
            parts.append(mux)
        } else if let session {
            parts.append("会话: \(session)")
        }
        let app = Self.nonEmpty(terminalApp)
        let termID = Self.nonEmpty(terminalID)
        if let app, let termID {
            parts.append("终端: \(app) (\(termID))")
        } else if let app {
            parts.append("终端: \(app)")
        } else if let termID {
            parts.append("终端 ID: \(termID)")
        }
        if let cleanTTY = Self.cleanedTTY(tty) {
            parts.append("TTY: \(cleanTTY)")
        }
        return parts.joined(separator: " · ")
    }

    public func merged(preferring fresher: TerminalSessionInfo?) -> TerminalSessionInfo {
        guard let fresher else { return self }
        return enriched(with: fresher)
    }

    public func enriched(with scanned: TerminalSessionInfo) -> TerminalSessionInfo {
        TerminalSessionInfo(
            terminalApp: Self.nonEmpty(scanned.terminalApp) ?? Self.nonEmpty(terminalApp),
            terminalID: Self.nonEmpty(scanned.terminalID) ?? Self.nonEmpty(terminalID),
            multiplexer: Self.nonEmpty(scanned.multiplexer) ?? Self.nonEmpty(multiplexer),
            multiplexerSession: Self.nonEmpty(scanned.multiplexerSession) ?? Self.nonEmpty(multiplexerSession),
            tabName: Self.nonEmpty(scanned.tabName) ?? Self.nonEmpty(tabName),
            paneID: Self.nonEmpty(scanned.paneID) ?? Self.nonEmpty(paneID),
            paneTitle: Self.nonEmpty(scanned.paneTitle) ?? Self.nonEmpty(paneTitle),
            tty: Self.cleanedTTY(scanned.tty) ?? Self.cleanedTTY(tty),
            isSplitPane: isSplitPane || scanned.isSplitPane,
            programTitle: Self.nonEmpty(scanned.programTitle) ?? Self.nonEmpty(programTitle),
            programState: Self.nonEmpty(scanned.programState) ?? Self.nonEmpty(programState)
        )
    }

    public func matchesPane(of other: TerminalSessionInfo) -> Bool {
        guard let lhsPane = Self.nonEmpty(paneID),
              let rhsPane = Self.nonEmpty(other.paneID),
              lhsPane == rhsPane else {
            return false
        }
        if let lhsMux = Self.nonEmpty(multiplexer)?.lowercased(),
           let rhsMux = Self.nonEmpty(other.multiplexer)?.lowercased(),
           lhsMux != rhsMux {
            return false
        }
        if let lhsSession = Self.nonEmpty(multiplexerSession),
           let rhsSession = Self.nonEmpty(other.multiplexerSession),
           lhsSession != rhsSession {
            return false
        }
        return true
    }

    func canInheritMetadata(from previous: TerminalSessionInfo) -> Bool {
        if let incomingPane = Self.nonEmpty(paneID),
           let previousPane = Self.nonEmpty(previous.paneID) {
            if incomingPane != previousPane {
                return false
            }
            if let lhsMux = Self.nonEmpty(multiplexer)?.lowercased(),
               let rhsMux = Self.nonEmpty(previous.multiplexer)?.lowercased(),
               lhsMux != rhsMux {
                return false
            }
            if let lhsSession = Self.nonEmpty(multiplexerSession),
               let rhsSession = Self.nonEmpty(previous.multiplexerSession),
               lhsSession != rhsSession {
                return false
            }
            return true
        }
        if Self.nonEmpty(paneID) == nil,
           let incomingTermID = Self.nonEmpty(terminalID),
           let previousTermID = Self.nonEmpty(previous.terminalID) {
            return incomingTermID == previousTermID
        }
        return true
    }

    private static func resolveTerminalApp(from environment: [String: String]) -> String? {
        if let termProgram = nonEmpty(environment["TERM_PROGRAM"]),
           let known = normalizedTerminalName(termProgram) {
            return known
        }
        if let bundleID = nonEmpty(environment["__CFBundleIdentifier"]),
           let known = normalizedTerminalName(bundleID) {
            return known
        }
        if nonEmpty(environment["TERN_PANE"]) != nil
            || nonEmpty(environment["TERN_PANE_SOCKET"]) != nil
            || nonEmpty(environment["TERN_DAEMON_SOCKET"]) != nil
            || nonEmpty(environment["TERN_EXE"]) != nil {
            return "Tern"
        }
        if let terminalVar = nonEmpty(environment["TERMINAL"]),
           let known = normalizedTerminalName(terminalVar) {
            return known
        }
        if nonEmpty(environment["GHOSTTY_SURFACE_ID"]) != nil {
            return "Ghostty"
        }
        if nonEmpty(environment["ITERM_SESSION_ID"]) != nil {
            return "iTerm2"
        }
        if nonEmpty(environment["WEZTERM_PANE"]) != nil {
            return "WezTerm"
        }
        if nonEmpty(environment["KITTY_WINDOW_ID"]) != nil {
            return "Kitty"
        }
        if nonEmpty(environment["WARP_SESSION_ID"]) != nil {
            return "Warp"
        }
        return nil
    }

    private static func normalizedTerminalName(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "tern", "so.stencil.tern":
            return "Tern"
        case "ghostty", "com.mitchellh.ghostty":
            return "Ghostty"
        case "iterm.app", "iterm2", "iterm", "com.googlecode.iterm2":
            return "iTerm2"
        case "apple_terminal", "terminal", "terminal.app", "com.apple.terminal":
            return "Terminal"
        case "wezterm", "com.github.wez.wezterm":
            return "WezTerm"
        case "kitty", "net.kovidgoyal.kitty":
            return "Kitty"
        case "warpterminal", "warp", "dev.warp.warp-stable", "dev.warp.warp-preview":
            return "Warp"
        case "vscode", "visual studio code", "com.microsoft.vscode", "com.microsoft.vscodeinsiders":
            return "VS Code"
        default:
            return nil
        }
    }

    private static func extractTmuxSession(from raw: String?) -> String? {
        guard let raw = nonEmpty(raw) else { return nil }
        guard let socketPart = raw.split(separator: ",", maxSplits: 1).first else {
            return nil
        }
        let socketName = URL(fileURLWithPath: String(socketPart)).lastPathComponent
        return nonEmpty(socketName)
    }

    private static func shortenedTerminalID(_ id: String) -> String {
        if id.count <= 10 {
            return id
        }
        if id.lowercased().hasPrefix("0x") {
            return String(id.suffix(6))
        }
        if id.contains("-"),
           let first = id.split(separator: "-", maxSplits: 1).first,
           first.count >= 4 && first.count <= 10 {
            return String(first)
        }
        return String(id.suffix(6))
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func cleanedTTY(_ value: String?) -> String? {
        guard var trimmed = nonEmpty(value) else { return nil }
        if trimmed == "?" || trimmed == "??" || trimmed.lowercased() == "not a tty" {
            return nil
        }
        if trimmed.hasPrefix("/dev/") {
            trimmed = String(trimmed.dropFirst("/dev/".count))
        }
        return nonEmpty(trimmed)
    }
}

public struct AgentSessionRuntimeInfo: Hashable, Codable, Sendable {
    public var agentID: String
    public var conversationID: String
    public var transcriptPath: String?
    public var lsAddress: String?
    public var csrfToken: String?
    public var agentPID: Int32?
    public var observedAt: Date

    public init(
        agentID: String,
        conversationID: String,
        transcriptPath: String? = nil,
        lsAddress: String? = nil,
        csrfToken: String? = nil,
        agentPID: Int32? = nil,
        observedAt: Date = Date()
    ) {
        self.agentID = agentID
        self.conversationID = conversationID
        self.transcriptPath = transcriptPath
        self.lsAddress = lsAddress
        self.csrfToken = csrfToken
        self.agentPID = agentPID
        self.observedAt = observedAt
    }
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
    public var terminalInfo: TerminalSessionInfo?
    public var lastUpdated: Date
    public var isDeepIntegrated: Bool
    public var quickActionLabel: String
    public var conversationID: String?
    public var parentConversationID: String?
    public var conversationTitle: String?
    public var isAgentViewSession: Bool

    public var isSubagent: Bool {
        guard let parent = TerminalSessionInfo.nonEmpty(parentConversationID) else {
            return false
        }
        guard let current = TerminalSessionInfo.nonEmpty(conversationID) else {
            return true
        }
        return parent != current
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case company
        case source
        case status
        case subtitle
        case workspacePath
        case processIdentifier
        case bundleIdentifier
        case terminalInfo
        case lastUpdated
        case isDeepIntegrated
        case quickActionLabel
        case conversationID
        case parentConversationID
        case conversationTitle
        case isAgentViewSession
    }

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
        terminalInfo: TerminalSessionInfo? = nil,
        lastUpdated: Date = Date(),
        isDeepIntegrated: Bool = false,
        quickActionLabel: String = "打开",
        conversationID: String? = nil,
        parentConversationID: String? = nil,
        conversationTitle: String? = nil,
        isAgentViewSession: Bool = false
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
        self.terminalInfo = terminalInfo
        self.lastUpdated = lastUpdated
        self.isDeepIntegrated = isDeepIntegrated
        self.quickActionLabel = quickActionLabel
        self.conversationID = conversationID
        self.parentConversationID = parentConversationID
        self.conversationTitle = conversationTitle
        self.isAgentViewSession = isAgentViewSession
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.company = try container.decode(AICompany.self, forKey: .company)
        self.source = try container.decode(AgentSourceKind.self, forKey: .source)
        self.status = try container.decode(AgentRunStatus.self, forKey: .status)
        self.subtitle = try container.decode(String.self, forKey: .subtitle)
        self.workspacePath = try container.decodeIfPresent(String.self, forKey: .workspacePath)
        self.processIdentifier = try container.decodeIfPresent(Int32.self, forKey: .processIdentifier)
        self.bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        self.terminalInfo = try container.decodeIfPresent(TerminalSessionInfo.self, forKey: .terminalInfo)
        self.lastUpdated = try container.decode(Date.self, forKey: .lastUpdated)
        self.isDeepIntegrated = try container.decode(Bool.self, forKey: .isDeepIntegrated)
        self.quickActionLabel = try container.decode(String.self, forKey: .quickActionLabel)
        self.conversationID = try container.decodeIfPresent(String.self, forKey: .conversationID)
        self.parentConversationID = try container.decodeIfPresent(String.self, forKey: .parentConversationID)
        self.conversationTitle = try container.decodeIfPresent(String.self, forKey: .conversationTitle)
        self.isAgentViewSession = try container.decodeIfPresent(Bool.self, forKey: .isAgentViewSession) ?? false
    }
}

public struct AgentSubagentNode: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var conversationID: String
    public var parentConversationID: String
    public var title: String
    public var status: AgentRunStatus
    public var lastUpdated: Date

    public init(
        id: String,
        conversationID: String,
        parentConversationID: String,
        title: String,
        status: AgentRunStatus,
        lastUpdated: Date = Date()
    ) {
        self.id = id
        self.conversationID = conversationID
        self.parentConversationID = parentConversationID
        self.title = title
        self.status = status
        self.lastUpdated = lastUpdated
    }
}

public struct AgentConversationNode: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var conversationID: String?
    public var title: String
    public var subtitle: String?
    public var status: AgentRunStatus
    public var isCurrent: Bool
    public var lastUpdated: Date
    public var subagents: [AgentSubagentNode]

    public init(
        id: String,
        conversationID: String? = nil,
        title: String,
        subtitle: String? = nil,
        status: AgentRunStatus,
        isCurrent: Bool,
        lastUpdated: Date = Date(),
        subagents: [AgentSubagentNode] = []
    ) {
        self.id = id
        self.conversationID = conversationID
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.isCurrent = isCurrent
        self.lastUpdated = lastUpdated
        self.subagents = subagents
    }
}

public struct AgentTreeNode: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var agent: AgentInstance
    public var conversations: [AgentConversationNode]
    public var isAgentView: Bool

    public init(
        id: String,
        agent: AgentInstance,
        conversations: [AgentConversationNode] = [],
        isAgentView: Bool = false
    ) {
        self.id = id
        self.agent = agent
        self.conversations = conversations
        self.isAgentView = isAgentView
    }
}

public enum ApprovalManagementMode: String, CaseIterable, Hashable, Codable, Sendable {
    case notifyOnly = "notify-only"
    case smartManaged = "smart"
    case strict = "strict"

    public var localizedTitle: String {
        switch self {
        case .notifyOnly:
            return "卡点必提醒模式（推荐）"
        case .smartManaged:
            return "高危直批 + 卡点提醒"
        case .strict:
            return "严格全拦截 + 卡点提醒"
        }
    }

    public var shortTitle: String {
        switch self {
        case .notifyOnly:
            return "卡点必提醒"
        case .smartManaged:
            return "高危直批"
        case .strict:
            return "严格全拦截"
        }
    }
}

public enum ApprovalRiskLevel: String, Hashable, Codable, Sendable {
    case normal
    case fileAccess
    case fileWrite
    case shellCommand
    case externalTool
    case externalPush
    case destructive

    public var localizedBadge: String {
        switch self {
        case .normal:
            return "常规操作"
        case .fileAccess:
            return "文件访问"
        case .fileWrite:
            return "文件写入"
        case .shellCommand:
            return "命令执行"
        case .externalTool:
            return "外部工具"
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

    private static let fileReadTools: Set<String> = [
        "read_file",
        "view_file",
        "view_file_outline",
        "view_code_item",
        "list_dir",
        "find_by_name",
        "grep_search",
        "read_resource",
        "glob",
        "grep",
        "ls"
    ]

    private static let nonInteractiveSafeTools: Set<String> = [
        "update_steps",
        "manage_task",
        "manage_subagents",
        "define_subagent",
        "invoke_subagent",
        "send_message",
        "list_resources",
        "search_web",
        "schedule",
        "swarm",
        "run_workflow"
    ]

    private static let interactiveUserPromptTools: Set<String> = [
        "ask_question"
    ]

    private static let mcpTools: Set<String> = [
        "call_mcp_tool",
        "mcp_tool",
        "mcp_call"
    ]

    private static let urlOrBrowserTools: Set<String> = [
        "read_url",
        "read_url_content",
        "fetch_url",
        "download_url",
        "execute_url",
        "open_url",
        "open_browser_url",
        "web_fetch"
    ]

    public static func classify(toolName: String, commandPreview: String) -> ApprovalRiskLevel {
        let normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedCommand = commandPreview.trimmingCharacters(in: .whitespacesAndNewlines)

        if isDestructiveTool(normalizedTool)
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

        if isFileWriteTool(normalizedTool) {
            return .fileWrite
        }

        if isCommandTool(normalizedTool) {
            return .shellCommand
        }

        return .normal
    }

    public static func classify(
        toolName: String,
        commandPreview: String,
        targetPath: String?,
        workspacePaths: [String],
        cwd: String?,
        bypassSandbox: Bool = false
    ) -> ApprovalRiskLevel {
        let normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedCommand = commandPreview.trimmingCharacters(in: .whitespacesAndNewlines)

        if isDestructiveTool(normalizedTool)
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

        if isMCPTool(normalizedTool) || isURLOrBrowserTool(normalizedTool) {
            return .externalTool
        }

        if isFileWriteTool(normalizedTool) {
            return .fileWrite
        }

        if isCommandTool(normalizedTool) {
            return .shellCommand
        }

        if isFileReadTool(normalizedTool) {
            if let targetPath = targetPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !targetPath.isEmpty {
                var roots = workspacePaths
                if let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    roots.append(cwd)
                }
                if !roots.isEmpty && !isPathInsideRoots(targetPath, roots: roots) {
                    return .fileAccess
                }
            }
            return .normal
        }

        if isInternalSafeTool(normalizedTool) {
            return .normal
        }

        if bypassSandbox {
            return .shellCommand
        }

        return normalizedTool.isEmpty ? .normal : .externalTool
    }

    public static func isCommandTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return commandTools.contains(normalized)
    }

    public static func isFileReadTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return fileReadTools.contains(normalized)
    }

    public static func isFileWriteTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isMCPTool(normalized) || isURLOrBrowserTool(normalized) || isFileReadTool(normalized) {
            return false
        }
        return fileWriteTools.contains(normalized)
            || normalized.contains("write")
            || normalized.contains("edit")
            || normalized.contains("patch")
    }

    public static func isDestructiveTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return destructiveTools.contains(normalized)
    }

    public static func isMCPTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return mcpTools.contains(normalized)
            || normalized.hasPrefix("mcp__")
            || normalized.hasPrefix("mcp_")
            || normalized.contains("_mcp_")
    }

    public static func isURLOrBrowserTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return urlOrBrowserTools.contains(normalized)
            || normalized.hasPrefix("browser_")
    }

    public static func isNonInteractiveSafeTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return nonInteractiveSafeTools.contains(normalized)
    }

    public static func isInteractiveUserPromptTool(_ toolName: String) -> Bool {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return interactiveUserPromptTools.contains(normalized)
    }

    public static func isInternalSafeTool(_ toolName: String) -> Bool {
        isNonInteractiveSafeTool(toolName) || isInteractiveUserPromptTool(toolName)
    }

    public static func isPathInsideRoots(_ path: String, roots: [String]) -> Bool {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return true }

        let cleanedRoots = roots
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanedRoots.isEmpty else { return false }

        let expandedPath = (trimmedPath as NSString).expandingTildeInPath
        let normalizedTarget: String
        if expandedPath.hasPrefix("/") {
            normalizedTarget = URL(fileURLWithPath: expandedPath)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
        } else {
            // Relative paths are resolved against the primary root and checked for traversal escapes.
            let baseRoot = (cleanedRoots[0] as NSString).expandingTildeInPath
            normalizedTarget = URL(fileURLWithPath: baseRoot, isDirectory: true)
                .appendingPathComponent(expandedPath)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
        }

        for rawRoot in cleanedRoots {
            let expandedRoot = (rawRoot as NSString).expandingTildeInPath
            let normalizedRoot = URL(fileURLWithPath: expandedRoot)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
            if normalizedTarget == normalizedRoot {
                return true
            }
            let prefix = normalizedRoot == "/" ? "/" : normalizedRoot + "/"
            if normalizedTarget.hasPrefix(prefix) {
                return true
            }
        }
        return false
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
    public var persistUntilDismissed: Bool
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
        case persistUntilDismissed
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
        persistUntilDismissed: Bool = false,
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
        self.persistUntilDismissed = persistUntilDismissed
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
        self.persistUntilDismissed = try container.decodeIfPresent(Bool.self, forKey: .persistUntilDismissed) ?? false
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

public struct ScheduledReminderJob: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var enabled: Bool
    public var hour: Int
    public var minute: Int
    public var executable: String
    public var arguments: [String]
    public var workingDirectory: String?
    public var timeoutSeconds: Int
    public var noticeTitle: String
    public var badgeText: String
    public var source: String
    public var company: AICompany
    public var autoExpand: Bool
    public var persistUntilDismissed: Bool
    public var runMissedToday: Bool
    public var skipIfEmptyOutput: Bool
    public var errorOutputPatterns: [String]
    public var suppressOutputPatterns: [String]

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case enabled
        case hour
        case minute
        case executable
        case arguments
        case workingDirectory
        case timeoutSeconds
        case noticeTitle
        case badgeText
        case source
        case company
        case autoExpand
        case persistUntilDismissed
        case runMissedToday
        case skipIfEmptyOutput
        case errorOutputPatterns
        case suppressOutputPatterns
    }

    public init(
        id: String,
        name: String,
        enabled: Bool = true,
        hour: Int,
        minute: Int,
        executable: String,
        arguments: [String] = [],
        workingDirectory: String? = nil,
        timeoutSeconds: Int = 60,
        noticeTitle: String,
        badgeText: String = "每日提醒",
        source: String,
        company: AICompany = .custom("定时"),
        autoExpand: Bool = true,
        persistUntilDismissed: Bool = false,
        runMissedToday: Bool = true,
        skipIfEmptyOutput: Bool = true,
        errorOutputPatterns: [String] = [],
        suppressOutputPatterns: [String] = []
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.hour = hour
        self.minute = minute
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.timeoutSeconds = timeoutSeconds
        self.noticeTitle = noticeTitle
        self.badgeText = badgeText
        self.source = source
        self.company = company
        self.autoExpand = autoExpand
        self.persistUntilDismissed = persistUntilDismissed
        self.runMissedToday = runMissedToday
        self.skipIfEmptyOutput = skipIfEmptyOutput
        self.errorOutputPatterns = errorOutputPatterns
        self.suppressOutputPatterns = suppressOutputPatterns
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.hour = try container.decode(Int.self, forKey: .hour)
        self.minute = try container.decode(Int.self, forKey: .minute)
        self.executable = try container.decode(String.self, forKey: .executable)
        self.arguments = try container.decodeIfPresent([String].self, forKey: .arguments) ?? []
        self.workingDirectory = try container.decodeIfPresent(String.self, forKey: .workingDirectory)
        self.timeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? 60
        self.noticeTitle = try container.decode(String.self, forKey: .noticeTitle)
        self.badgeText = try container.decodeIfPresent(String.self, forKey: .badgeText) ?? "每日提醒"
        self.source = try container.decode(String.self, forKey: .source)
        self.company = try container.decodeIfPresent(AICompany.self, forKey: .company) ?? .custom("定时")
        self.autoExpand = try container.decodeIfPresent(Bool.self, forKey: .autoExpand) ?? true
        self.persistUntilDismissed = try container.decodeIfPresent(Bool.self, forKey: .persistUntilDismissed) ?? false
        self.runMissedToday = try container.decodeIfPresent(Bool.self, forKey: .runMissedToday) ?? true
        self.skipIfEmptyOutput = try container.decodeIfPresent(Bool.self, forKey: .skipIfEmptyOutput) ?? true
        self.errorOutputPatterns = try container.decodeIfPresent([String].self, forKey: .errorOutputPatterns) ?? []
        self.suppressOutputPatterns = try container.decodeIfPresent([String].self, forKey: .suppressOutputPatterns) ?? []
    }

    public static func defaultWzwDailyCourtNoticeJob(
        homeDirectory: String = NSHomeDirectory()
    ) -> ScheduledReminderJob {
        ScheduledReminderJob(
            id: "daily-search-wzw",
            name: "法院公告每日查询 (王紫薇)",
            enabled: true,
            hour: 8,
            minute: 0,
            executable: "\(homeDirectory)/.venvs/tools/bin/python",
            arguments: ["/Users/lixuekaibit/workspace/test/search-wzw.py", "王紫薇", "2026-12"],
            workingDirectory: "/Users/lixuekaibit/workspace/test",
            timeoutSeconds: 60,
            noticeTitle: "法院公告新动态 · 王紫薇",
            badgeText: "每日提醒",
            source: "法院公告监控",
            company: .custom("提醒"),
            autoExpand: true,
            persistUntilDismissed: false,
            runMissedToday: true,
            skipIfEmptyOutput: true,
            errorOutputPatterns: [
                "查询失败",
                "Traceback \\(most recent call last\\)",
                "非 JSON 响应"
            ],
            suppressOutputPatterns: [
                "暂无\\s+\\d{4}-\\d{2}-\\d{2}\\s+之后的新增公告"
            ]
        )
    }
}

public struct ScheduledReminderJobExecutionResult: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool
    public var launchError: String?
    public var executedAt: Date

    public init(
        exitCode: Int32 = 0,
        stdout: String = "",
        stderr: String = "",
        timedOut: Bool = false,
        launchError: String? = nil,
        executedAt: Date = Date()
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.launchError = launchError
        self.executedAt = executedAt
    }
}

public enum ScheduledReminderEvaluation: Equatable, Sendable {
    case notify(ExtensionNotice)
    case suppressed(reason: String)
}

public struct ScheduledReminderJobRunRecord: Hashable, Codable, Sendable {
    public var jobID: String
    public var lastRunDay: String
    public var lastRunAt: Date
    public var lastStatus: String
    public var lastSummary: String?

    public init(
        jobID: String,
        lastRunDay: String,
        lastRunAt: Date,
        lastStatus: String,
        lastSummary: String? = nil
    ) {
        self.jobID = jobID
        self.lastRunDay = lastRunDay
        self.lastRunAt = lastRunAt
        self.lastStatus = lastStatus
        self.lastSummary = lastSummary
    }
}
