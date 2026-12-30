import Foundation

public enum AgyPermissionMode: String, Hashable, Codable, Sendable {
    case defaultMode = "default"
    case acceptEdits = "accept-edits"
    case auto = "auto"
    case plan = "plan"
    case proceedInSandbox = "proceed-in-sandbox"
    case bypassPermissions = "bypass-permissions"
    case unknown

    static func parse(_ raw: String) -> AgyPermissionMode {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "default", "request-review", "request_review", "requestreview":
            return .defaultMode
        case "accept-edits", "acceptedits", "accept_edits", "auto-edit", "auto_edit", "autoedit":
            return .acceptEdits
        case "auto":
            return .auto
        case "plan":
            return .plan
        case "proceed-in-sandbox", "proceed_in_sandbox", "proceedinsandbox":
            return .proceedInSandbox
        case "bypass-permissions", "bypasspermissions", "bypass_permissions",
             "turbo", "yolo", "dontask", "dont-ask", "dont_ask",
             "always-proceed", "always_proceed":
            return .bypassPermissions
        default:
            return .unknown
        }
    }
}

public enum AgyPermissionRuleVerdict: Equatable, Sendable {
    case deny
    case ask
    case allow
    case unspecified
}

public struct AgyPermissionSettings: Equatable, Sendable {
    public static var defaultGlobalSettingsURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".gemini/antigravity-cli/settings.json", isDirectory: false)
    }

    public static var defaultSharedConfigURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".gemini/config/config.json", isDirectory: false)
    }

    public static var defaultProjectsDirectoryURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".gemini/config/projects", isDirectory: true)
    }

    private static let workspaceSettingsRelativePaths: [String] = [
        ".gemini/settings.json",
        ".gemini/settings.local.json",
        ".agents/settings.json",
        ".agents/settings.local.json",
        ".agent/settings.json",
        ".agent/settings.local.json"
    ]

    private static let projectRootKeys: [String] = [
        "workspacePath",
        "workspacePaths",
        "projectPath",
        "projectRoot",
        "rootPath",
        "path",
        "cwd",
        "directory"
    ]

    public var allow: [String]
    public var ask: [String]
    public var deny: [String]
    public var permissionMode: AgyPermissionMode
    public var terminalSandboxEnabled: Bool?

    public init(
        allow: [String] = [],
        ask: [String] = [],
        deny: [String] = [],
        permissionMode: AgyPermissionMode = .defaultMode,
        terminalSandboxEnabled: Bool? = nil
    ) {
        self.allow = allow
        self.ask = ask
        self.deny = deny
        self.permissionMode = permissionMode
        self.terminalSandboxEnabled = terminalSandboxEnabled
    }

    public static func parse(data: Data) -> AgyPermissionSettings {
        parseInternal(data: data).settings
    }

    public static func loadMerged(
        globalURL: URL? = defaultGlobalSettingsURL,
        sharedConfigURL: URL? = defaultSharedConfigURL,
        projectsDirectoryURL: URL? = defaultProjectsDirectoryURL,
        workspacePaths: [String] = [],
        cwd: String? = nil
    ) -> AgyPermissionSettings {
        var allow: [String] = []
        var ask: [String] = []
        var deny: [String] = []
        var resolvedMode: AgyPermissionMode = .defaultMode
        var resolvedSandbox: Bool?

        var rawRoots = workspacePaths
        if let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawRoots.append(cwd)
        }

        var uniqueRoots: [String] = []
        var seenRoots = Set<String>()
        for rawRoot in rawRoots {
            let trimmed = rawRoot.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let normalized = normalizePath(trimmed, relativeTo: nil)
            if seenRoots.insert(normalized).inserted {
                uniqueRoots.append(normalized)
            }
        }

        var candidateURLs: [URL] = []
        if let sharedConfigURL {
            candidateURLs.append(sharedConfigURL)
        }
        if let globalURL {
            candidateURLs.append(globalURL)
            if globalURL.lastPathComponent == "settings.json" {
                let localSibling = globalURL
                    .deletingLastPathComponent()
                    .appendingPathComponent("settings.local.json", isDirectory: false)
                candidateURLs.append(localSibling)
            }
        }

        func apply(_ parsed: (settings: AgyPermissionSettings, hasExplicitMode: Bool)) {
            appendUnique(parsed.settings.allow, into: &allow)
            appendUnique(parsed.settings.ask, into: &ask)
            appendUnique(parsed.settings.deny, into: &deny)
            if parsed.hasExplicitMode {
                resolvedMode = parsed.settings.permissionMode
            }
            if let sandbox = parsed.settings.terminalSandboxEnabled {
                resolvedSandbox = sandbox
            }
        }

        for url in candidateURLs {
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url) else {
                continue
            }
            apply(parseInternal(data: data))
        }

        if let projectsDirectoryURL, !uniqueRoots.isEmpty,
           let entries = try? FileManager.default.contentsOfDirectory(
               at: projectsDirectoryURL,
               includingPropertiesForKeys: nil,
               options: [.skipsHiddenFiles]
           ) {
            let jsonFiles = entries
                .filter { $0.pathExtension.lowercased() == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            for fileURL in jsonFiles {
                guard let data = try? Data(contentsOf: fileURL),
                      let object = try? JSONSerialization.jsonObject(with: data),
                      let dict = object as? [String: Any],
                      projectJSONMatchesRoots(dict, roots: uniqueRoots) else {
                    continue
                }
                apply(parseInternal(dict: dict))
            }
        }

        for root in uniqueRoots {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            for relativePath in workspaceSettingsRelativePaths {
                let url = rootURL.appendingPathComponent(relativePath, isDirectory: false)
                guard FileManager.default.fileExists(atPath: url.path),
                      let data = try? Data(contentsOf: url) else {
                    continue
                }
                apply(parseInternal(data: data))
            }
        }

        return AgyPermissionSettings(
            allow: allow,
            ask: ask,
            deny: deny,
            permissionMode: resolvedMode,
            terminalSandboxEnabled: resolvedSandbox
        )
    }

    public static func splitCommandSegments(_ rawCommand: String) -> [String] {
        let chars = Array(rawCommand)
        var segments: [String] = []
        var current = ""
        var inSingleQuote = false
        var inAnsiCSingleQuote = false
        var inDoubleQuote = false
        var prevUnquotedRedirectChar: Character?
        var index = 0

        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                segments.append(trimmed)
            }
            current.removeAll(keepingCapacity: true)
            prevUnquotedRedirectChar = nil
        }

        while index < chars.count {
            let ch = chars[index]
            if inSingleQuote {
                current.append(ch)
                if ch == "'" {
                    inSingleQuote = false
                }
                prevUnquotedRedirectChar = nil
                index += 1
                continue
            }

            if inAnsiCSingleQuote {
                if ch == "\\", index + 1 < chars.count {
                    current.append(ch)
                    current.append(chars[index + 1])
                    index += 2
                } else {
                    current.append(ch)
                    if ch == "'" {
                        inAnsiCSingleQuote = false
                    }
                    index += 1
                }
                prevUnquotedRedirectChar = nil
                continue
            }

            if inDoubleQuote {
                if ch == "\\", index + 1 < chars.count {
                    current.append(ch)
                    current.append(chars[index + 1])
                    index += 2
                } else {
                    current.append(ch)
                    if ch == "\"" {
                        inDoubleQuote = false
                    }
                    index += 1
                }
                prevUnquotedRedirectChar = nil
                continue
            }

            // Unquoted state
            if ch == "\\", index + 1 < chars.count {
                current.append(ch)
                current.append(chars[index + 1])
                prevUnquotedRedirectChar = nil
                index += 2
                continue
            }

            if ch == "$", index + 1 < chars.count, chars[index + 1] == "'" {
                inAnsiCSingleQuote = true
                current.append(ch)
                current.append(chars[index + 1])
                prevUnquotedRedirectChar = nil
                index += 2
                continue
            }

            if ch == "'" {
                inSingleQuote = true
                current.append(ch)
                prevUnquotedRedirectChar = nil
                index += 1
                continue
            }

            if ch == "\"" {
                inDoubleQuote = true
                current.append(ch)
                prevUnquotedRedirectChar = nil
                index += 1
                continue
            }

            if ch == ";" || ch == "\n" || ch == "\r" || ch == "\r\n" {
                flush()
                index += 1
                continue
            }

            if ch == "|" {
                if prevUnquotedRedirectChar == ">" {
                    current.append(ch)
                    prevUnquotedRedirectChar = nil
                    index += 1
                    continue
                }
                flush()
                if index + 1 < chars.count, chars[index + 1] == "|" || chars[index + 1] == "&" {
                    index += 2
                } else {
                    index += 1
                }
                continue
            }

            if ch == "&" {
                if index + 1 < chars.count, chars[index + 1] == "&" {
                    flush()
                    index += 2
                    continue
                }
                let nextIsRedirect = index + 1 < chars.count && chars[index + 1] == ">"
                if prevUnquotedRedirectChar != nil || nextIsRedirect {
                    current.append(ch)
                    prevUnquotedRedirectChar = nil
                    index += 1
                    continue
                }
                flush()
                index += 1
                continue
            }

            current.append(ch)
            prevUnquotedRedirectChar = (ch == ">" || ch == "<") ? ch : nil
            index += 1
        }

        flush()
        return segments
    }

    public static func hasDynamicShellConstruct(_ segment: String) -> Bool {
        let chars = Array(segment)
        var inSingleQuote = false
        var inDoubleQuote = false
        var braceCommaStack: [Bool] = []
        var index = 0

        while index < chars.count {
            let ch = chars[index]
            if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                }
                index += 1
                continue
            }

            if inDoubleQuote {
                if ch == "\\", index + 1 < chars.count {
                    index += 2
                    continue
                }
                if ch == "\"" {
                    inDoubleQuote = false
                    index += 1
                    continue
                }
                if ch == "`" {
                    return true
                }
                if ch == "$", index + 1 < chars.count, isShellExpansionStart(chars[index + 1]) {
                    return true
                }
                index += 1
                continue
            }

            // Unquoted state
            if ch == "\\", index + 1 < chars.count {
                index += 2
                continue
            }
            if ch == "'" {
                inSingleQuote = true
                index += 1
                continue
            }
            if ch == "\"" {
                inDoubleQuote = true
                index += 1
                continue
            }
            if ch == "`" {
                return true
            }
            if ch == "$", index + 1 < chars.count {
                if chars[index + 1] == "'" || isShellExpansionStart(chars[index + 1]) {
                    return true
                }
            }
            if (ch == "<" || ch == ">"), index + 1 < chars.count, chars[index + 1] == "(" {
                return true
            }
            if ch == "{" {
                braceCommaStack.append(false)
                index += 1
                continue
            }
            if ch == ",", !braceCommaStack.isEmpty {
                braceCommaStack[braceCommaStack.count - 1] = true
                index += 1
                continue
            }
            if ch == ".", !braceCommaStack.isEmpty, index + 1 < chars.count, chars[index + 1] == "." {
                braceCommaStack[braceCommaStack.count - 1] = true
                index += 2
                continue
            }
            if ch == "}", let hadComma = braceCommaStack.popLast() {
                if hadComma {
                    return true
                }
                index += 1
                continue
            }
            index += 1
        }

        return false
    }

    private static func isShellExpansionStart(_ ch: Character) -> Bool {
        if let ascii = ch.asciiValue {
            let isUpper = ascii >= 65 && ascii <= 90
            let isLower = ascii >= 97 && ascii <= 122
            let isDigit = ascii >= 48 && ascii <= 57
            if isUpper || isLower || isDigit {
                return true
            }
        }
        switch ch {
        case "_", "{", "(", "?", "*", "@", "#", "!", "$", "-":
            return true
        default:
            return false
        }
    }

    public func evaluate(
        toolName: String,
        commandPreview: String,
        targetPath: String? = nil,
        targetURL: String? = nil,
        mcpServer: String? = nil,
        mcpTool: String? = nil,
        workspacePaths: [String] = [],
        cwd: String? = nil,
        bypassSandbox: Bool = false
    ) -> AgyPermissionRuleVerdict {
        let context = MatchContext(
            toolName: toolName,
            commandPreview: commandPreview,
            targetPath: targetPath,
            targetURL: targetURL,
            mcpServer: mcpServer,
            mcpTool: mcpTool,
            workspacePaths: workspacePaths,
            cwd: cwd,
            bypassSandbox: bypassSandbox
        )

        if matchesList(deny, context: context, listKind: .deny) {
            return .deny
        }
        if matchesList(ask, context: context, listKind: .ask) {
            return .ask
        }
        if matchesList(allow, context: context, listKind: .allow) {
            return .allow
        }
        return .unspecified
    }

    private enum RuleListKind {
        case allow
        case ask
        case deny
    }

    private struct CommandSegment {
        let normalized: String
        let hasDynamicConstruct: Bool
    }

    private struct MatchContext {
        let normalizedTool: String
        let normalizedCommand: String
        let commandSegments: [CommandSegment]
        let resolvedPath: String?
        let host: String?
        let mcpServer: String?
        let mcpTool: String?
        let baseRoot: String?
        let bypassSandbox: Bool

        init(
            toolName: String,
            commandPreview: String,
            targetPath: String?,
            targetURL: String?,
            mcpServer: String?,
            mcpTool: String?,
            workspacePaths: [String],
            cwd: String?,
            bypassSandbox: Bool
        ) {
            self.normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.normalizedCommand = AgyPermissionSettings.normalizeCommandText(commandPreview)
            self.bypassSandbox = bypassSandbox
            if ApprovalRiskClassifier.isCommandTool(normalizedTool) {
                self.commandSegments = AgyPermissionSettings.splitCommandSegments(commandPreview).map { rawSegment in
                    CommandSegment(
                        normalized: AgyPermissionSettings.normalizeCommandText(rawSegment),
                        hasDynamicConstruct: AgyPermissionSettings.hasDynamicShellConstruct(rawSegment)
                    )
                }
            } else {
                self.commandSegments = []
            }

            let firstWorkspace = workspacePaths
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty })
            let cleanedCwd = cwd?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.baseRoot = (cleanedCwd?.isEmpty == false ? cleanedCwd : firstWorkspace)

            let rawPath = targetPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let rawPath, !rawPath.isEmpty {
                self.resolvedPath = AgyPermissionSettings.normalizePath(rawPath, relativeTo: baseRoot)
            } else if ApprovalRiskClassifier.isFileReadTool(normalizedTool)
                || ApprovalRiskClassifier.isFileWriteTool(normalizedTool)
                || ApprovalRiskClassifier.isDestructiveTool(normalizedTool) {
                let fallback = commandPreview.trimmingCharacters(in: .whitespacesAndNewlines)
                self.resolvedPath = fallback.isEmpty
                    ? nil
                    : AgyPermissionSettings.normalizePath(fallback, relativeTo: baseRoot)
            } else {
                self.resolvedPath = nil
            }

            let rawURL = targetURL?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let rawURL, !rawURL.isEmpty {
                self.host = AgyPermissionSettings.extractHost(from: rawURL)
            } else if ApprovalRiskClassifier.isURLOrBrowserTool(normalizedTool) {
                self.host = AgyPermissionSettings.extractHost(from: commandPreview)
            } else {
                self.host = nil
            }

            let parsedMCP = AgyPermissionSettings.extractMCPIdentifiers(
                toolName: normalizedTool,
                commandPreview: commandPreview,
                explicitServer: mcpServer,
                explicitTool: mcpTool
            )
            self.mcpServer = parsedMCP.server
            self.mcpTool = parsedMCP.tool
        }
    }

    private func matchesList(_ rules: [String], context: MatchContext, listKind: RuleListKind) -> Bool {
        guard !rules.isEmpty else { return false }

        if !ApprovalRiskClassifier.isCommandTool(context.normalizedTool) {
            return rules.contains { matchesRule($0, context: context, listKind: listKind) }
        }

        // First check non-command rules (e.g., tool(run_command), tool(*)).
        var commandTargets: [String] = []
        for rawRule in rules {
            guard let parsed = parseRule(rawRule) else { continue }
            let appliesUnsandboxed = parsed.action == "unsandboxed"
                && (listKind == .allow || context.bypassSandbox)
            if parsed.action == "command" || appliesUnsandboxed {
                commandTargets.append(parsed.target)
            } else if parsed.action == "unsandboxed" {
                continue
            } else if matchesParsedRule(parsed, context: context, listKind: listKind) {
                return true
            }
        }

        guard !commandTargets.isEmpty else { return false }

        switch listKind {
        case .deny, .ask:
            if commandTargets.contains(where: {
                Self.matchesCommandTarget($0, command: context.normalizedCommand, allowPrefixMatch: true)
            }) {
                return true
            }
            return context.commandSegments.contains { segment in
                commandTargets.contains(where: {
                    Self.matchesCommandTarget($0, command: segment.normalized, allowPrefixMatch: true)
                })
            }

        case .allow:
            if context.commandSegments.count == 1 {
                let segment = context.commandSegments[0]
                return commandTargets.contains(where: {
                    Self.matchesCommandTarget(
                        $0,
                        command: segment.normalized,
                        allowPrefixMatch: !segment.hasDynamicConstruct
                    )
                })
            }

            if commandTargets.contains(where: {
                Self.matchesExactFullCommandTarget($0, command: context.normalizedCommand)
            }) {
                return true
            }

            guard !context.commandSegments.isEmpty else {
                return false
            }

            return context.commandSegments.allSatisfy { segment in
                commandTargets.contains(where: {
                    Self.matchesCommandTarget(
                        $0,
                        command: segment.normalized,
                        allowPrefixMatch: !segment.hasDynamicConstruct
                    )
                })
            }
        }
    }

    private func matchesRule(_ rawRule: String, context: MatchContext, listKind: RuleListKind) -> Bool {
        guard let parsed = parseRule(rawRule) else {
            return false
        }
        return matchesParsedRule(parsed, context: context, listKind: listKind)
    }

    private func matchesParsedRule(
        _ parsed: (action: String, target: String),
        context: MatchContext,
        listKind: RuleListKind
    ) -> Bool {
        switch parsed.action {
        case "read_file":
            let isRead = ApprovalRiskClassifier.isFileReadTool(context.normalizedTool)
            let isWrite = ApprovalRiskClassifier.isFileWriteTool(context.normalizedTool)
                || ApprovalRiskClassifier.isDestructiveTool(context.normalizedTool)
            // Antigravity implication: denying read_file also denies write_file on the same target.
            let applies: Bool = switch listKind {
            case .deny:
                isRead || isWrite
            case .allow, .ask:
                isRead
            }
            guard applies, let target = context.resolvedPath else {
                return false
            }
            return Self.matchesPathTarget(parsed.target, path: target, baseRoot: context.baseRoot)

        case "write_file":
            let isRead = ApprovalRiskClassifier.isFileReadTool(context.normalizedTool)
            let isWrite = ApprovalRiskClassifier.isFileWriteTool(context.normalizedTool)
                || ApprovalRiskClassifier.isDestructiveTool(context.normalizedTool)
            // Antigravity implication: allowing write_file also grants read_file on the same target.
            let applies: Bool = switch listKind {
            case .allow:
                isWrite || isRead
            case .ask, .deny:
                isWrite
            }
            guard applies, let target = context.resolvedPath else {
                return false
            }
            return Self.matchesPathTarget(parsed.target, path: target, baseRoot: context.baseRoot)

        case "command":
            guard ApprovalRiskClassifier.isCommandTool(context.normalizedTool) else {
                return false
            }
            return Self.matchesCommandTarget(parsed.target, command: context.normalizedCommand, allowPrefixMatch: true)

        case "unsandboxed":
            guard ApprovalRiskClassifier.isCommandTool(context.normalizedTool),
                  listKind == .allow || context.bypassSandbox else {
                return false
            }
            return Self.matchesCommandTarget(parsed.target, command: context.normalizedCommand, allowPrefixMatch: true)

        case "mcp":
            guard ApprovalRiskClassifier.isMCPTool(context.normalizedTool) else {
                return false
            }
            return Self.matchesMCPTarget(parsed.target, server: context.mcpServer, tool: context.mcpTool)

        case "read_url", "execute_url", "download_url":
            guard ApprovalRiskClassifier.isURLOrBrowserTool(context.normalizedTool),
                  let host = context.host else {
                return false
            }
            return Self.matchesDomainTarget(parsed.target, host: host)

        case "tool":
            let target = parsed.target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if target == "*" {
                return true
            }
            return target == context.normalizedTool

        default:
            return false
        }
    }

    private func parseRule(_ raw: String) -> (action: String, target: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let openIdx = trimmed.firstIndex(of: "("),
              trimmed.hasSuffix(")") else {
            return nil
        }
        let rawAction = String(trimmed[..<openIdx])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let action = Self.normalizeRuleAction(rawAction)
        let innerStart = trimmed.index(after: openIdx)
        let innerEnd = trimmed.index(before: trimmed.endIndex)
        guard innerStart <= innerEnd else {
            return nil
        }
        let target = String(trimmed[innerStart..<innerEnd])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty, !target.isEmpty else {
            return nil
        }
        return (action, target)
    }

    private static func normalizeRuleAction(_ rawAction: String) -> String {
        switch rawAction {
        case "command", "run_command", "run_shell_command", "execute_command",
             "bash", "shell", "sh", "zsh":
            return "command"
        case "unsandboxed":
            return "unsandboxed"
        case "read_file", "view_file", "list_dir", "grep_search",
             "find_by_name", "glob", "grep":
            return "read_file"
        case "write_file", "edit_file", "write_to_file", "replace_file_content",
             "multi_replace_file_content", "apply_patch", "patch_file":
            return "write_file"
        case "mcp", "call_mcp_tool":
            return "mcp"
        case "read_url", "execute_url", "download_url", "fetch_url",
             "web_fetch", "browser", "open_url":
            return "read_url"
        case "tool":
            return "tool"
        default:
            return rawAction
        }
    }

    private static func normalizeCommandText(_ raw: String) -> String {
        let chars = Array(raw)
        var stripped = ""
        stripped.reserveCapacity(chars.count)
        var inSingleQuote = false
        var inAnsiCSingleQuote = false
        var inDoubleQuote = false
        var index = 0

        while index < chars.count {
            let ch = chars[index]
            if inSingleQuote {
                stripped.append(ch)
                if ch == "'" {
                    inSingleQuote = false
                }
                index += 1
                continue
            }

            if inAnsiCSingleQuote {
                if ch == "\\", index + 1 < chars.count {
                    stripped.append(ch)
                    stripped.append(chars[index + 1])
                    index += 2
                } else {
                    stripped.append(ch)
                    if ch == "'" {
                        inAnsiCSingleQuote = false
                    }
                    index += 1
                }
                continue
            }

            if inDoubleQuote {
                if ch == "\\", index + 1 < chars.count {
                    let next = chars[index + 1]
                    if next == "\n" || next == "\r\n" {
                        index += 2
                        continue
                    }
                    stripped.append(ch)
                    stripped.append(next)
                    index += 2
                } else {
                    stripped.append(ch)
                    if ch == "\"" {
                        inDoubleQuote = false
                    }
                    index += 1
                }
                continue
            }

            // Unquoted state
            if ch == "\\", index + 1 < chars.count {
                let next = chars[index + 1]
                if next == "\n" || next == "\r\n" {
                    index += 2
                    continue
                }
                stripped.append(ch)
                stripped.append(next)
                index += 2
                continue
            }

            if ch == "$", index + 1 < chars.count, chars[index + 1] == "'" {
                inAnsiCSingleQuote = true
                stripped.append(ch)
                stripped.append(chars[index + 1])
                index += 2
                continue
            }

            if ch == "'" {
                inSingleQuote = true
                stripped.append(ch)
                index += 1
                continue
            }

            if ch == "\"" {
                inDoubleQuote = true
                stripped.append(ch)
                index += 1
                continue
            }

            stripped.append(ch)
            index += 1
        }

        return stripped.split(whereSeparator: { $0.isWhitespace })
            .map { $0.lowercased() }
            .joined(separator: " ")
    }

    private static func matchesPathTarget(_ rawPattern: String, path: String, baseRoot: String?) -> Bool {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if pattern == "*" || pattern == "**" {
            return true
        }

        if pattern.hasSuffix("/*"), !pattern.dropLast(2).contains("*") {
            let dirPart = String(pattern.dropLast(2))
            let normalizedDir = normalizePath(dirPart.isEmpty ? "/" : dirPart, relativeTo: baseRoot)
            if path == normalizedDir {
                return true
            }
            let prefix = normalizedDir == "/" ? "/" : normalizedDir + "/"
            return path.hasPrefix(prefix)
        }

        if pattern.contains("*") {
            let expanded = (pattern as NSString).expandingTildeInPath
            let anchored: String
            if expanded.hasPrefix("/") {
                anchored = expanded
            } else if let baseRoot, !baseRoot.isEmpty {
                let normalizedRoot = normalizePath(baseRoot, relativeTo: nil)
                anchored = normalizedRoot == "/" ? "/" + expanded : normalizedRoot + "/" + expanded
            } else {
                anchored = expanded
            }

            let isAbsolute = anchored.hasPrefix("/")
            let components = anchored.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let normalizedAnchored: String
            if let firstWildcardIdx = components.firstIndex(where: { $0.contains("*") }) {
                let staticComponents = components[..<firstWildcardIdx]
                let wildcardSuffix = components[firstWildcardIdx...].joined(separator: "/")
                if isAbsolute {
                    let staticPrefix = staticComponents.isEmpty ? "/" : "/" + staticComponents.joined(separator: "/")
                    let normalizedPrefix = normalizePath(staticPrefix, relativeTo: nil)
                    normalizedAnchored = normalizedPrefix == "/"
                        ? "/" + wildcardSuffix
                        : normalizedPrefix + "/" + wildcardSuffix
                } else if !staticComponents.isEmpty {
                    let staticPrefix = (staticComponents.joined(separator: "/") as NSString).standardizingPath
                    normalizedAnchored = (staticPrefix.isEmpty || staticPrefix == ".")
                        ? wildcardSuffix
                        : staticPrefix + "/" + wildcardSuffix
                } else {
                    normalizedAnchored = wildcardSuffix
                }
            } else {
                normalizedAnchored = isAbsolute ? normalizePath(anchored, relativeTo: nil) : anchored
            }

            return matchesGlob(normalizedAnchored, value: path)
        }

        let normalizedPattern = normalizePath(pattern, relativeTo: baseRoot)
        if path == normalizedPattern {
            return true
        }
        let prefix = normalizedPattern == "/" ? "/" : normalizedPattern + "/"
        return path.hasPrefix(prefix)
    }

    private static func matchesExactFullCommandTarget(_ rawPattern: String, command: String) -> Bool {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if pattern == "*" {
            return true
        }
        guard !command.isEmpty else {
            return false
        }
        if pattern.lowercased().hasPrefix("regex:") {
            return false
        }
        let normalizedPattern = normalizeCommandText(pattern)
        guard !normalizedPattern.isEmpty,
              !normalizedPattern.hasSuffix(":*"),
              !normalizedPattern.contains("*") else {
            return false
        }
        return command == normalizedPattern
    }

    private static func matchesCommandTarget(
        _ rawPattern: String,
        command: String,
        allowPrefixMatch: Bool = true
    ) -> Bool {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if pattern == "*" {
            return true
        }
        guard !command.isEmpty else {
            return false
        }
        if pattern.lowercased().hasPrefix("regex:") {
            let regexPattern = String(pattern.dropFirst("regex:".count))
            guard !regexPattern.isEmpty else { return false }
            return command.range(of: regexPattern, options: [.regularExpression, .caseInsensitive]) != nil
        }

        var normalizedPattern = normalizeCommandText(pattern)
        guard !normalizedPattern.isEmpty else { return false }

        if normalizedPattern.hasSuffix(":*") {
            normalizedPattern = String(normalizedPattern.dropLast(2))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalizedPattern.isEmpty else { return false }
            return command == normalizedPattern
                || (allowPrefixMatch && command.hasPrefix(normalizedPattern + " "))
        }

        if normalizedPattern.contains("*") {
            return matchesGlob(normalizedPattern, value: command)
        }
        return command == normalizedPattern
            || (allowPrefixMatch && command.hasPrefix(normalizedPattern + " "))
    }

    private static func matchesMCPTarget(_ rawPattern: String, server: String?, tool: String?) -> Bool {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if pattern == "*" {
            return true
        }
        guard let server = server?.lowercased(), !server.isEmpty else {
            return false
        }
        if pattern.hasSuffix("/*") {
            let prefixServer = String(pattern.dropLast(2))
            return prefixServer == server
        }
        if let slashIdx = pattern.firstIndex(of: "/") {
            let expectedServer = String(pattern[..<slashIdx])
            let expectedTool = String(pattern[pattern.index(after: slashIdx)...])
            guard expectedServer == server else { return false }
            if expectedTool == "*" {
                return true
            }
            return tool?.lowercased() == expectedTool
        }
        return pattern == server
    }

    private static func matchesDomainTarget(_ rawPattern: String, host: String) -> Bool {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if pattern == "*" {
            return true
        }
        let normalizedHost = host.lowercased()
        let cleanedPattern = extractHost(from: pattern) ?? pattern
        if normalizedHost == cleanedPattern {
            return true
        }
        return normalizedHost.hasSuffix("." + cleanedPattern)
    }

    private static func matchesGlob(_ pattern: String, value: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*")
        let regex = "^" + escaped + "$"
        return value.range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func normalizePath(_ raw: String, relativeTo baseRoot: String?) -> String {
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return resolvePathWithExistingAncestor(URL(fileURLWithPath: expanded))
        }
        if let baseRoot, !baseRoot.isEmpty {
            let expandedRoot = (baseRoot as NSString).expandingTildeInPath
            let combined = URL(fileURLWithPath: expandedRoot, isDirectory: true)
                .appendingPathComponent(expanded)
            return resolvePathWithExistingAncestor(combined)
        }
        return URL(fileURLWithPath: expanded)
            .standardizedFileURL
            .path
    }

    private static func resolvePathWithExistingAncestor(_ url: URL) -> String {
        let standardized = url.standardizedFileURL.path
        guard standardized.hasPrefix("/") else {
            return standardized
        }
        var current = standardized
        var trailing: [String] = []
        let fileManager = FileManager.default
        while current != "/" {
            if fileManager.fileExists(atPath: current),
               let resolvedC = realpath(current, nil) {
                defer { free(resolvedC) }
                let resolved = stripMacOSPrivatePrefix(String(cString: resolvedC))
                if trailing.isEmpty {
                    return resolved
                }
                let suffix = trailing.reversed().joined(separator: "/")
                return resolved == "/" ? "/" + suffix : resolved + "/" + suffix
            }
            let last = (current as NSString).lastPathComponent
            let parent = (current as NSString).deletingLastPathComponent
            guard !last.isEmpty, parent != current else {
                break
            }
            trailing.append(last)
            current = parent
        }
        return standardized
    }

    private static func stripMacOSPrivatePrefix(_ path: String) -> String {
        #if os(macOS)
        for base in ["/private/tmp", "/private/etc", "/private/var"] {
            if path == base || path.hasPrefix(base + "/") {
                return String(path.dropFirst("/private".count))
            }
        }
        #endif
        return path
    }

    static func extractHost(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            return host.lowercased()
        }
        if !trimmed.contains("://"),
           let url = URL(string: "https://" + trimmed),
           let host = url.host,
           host.contains(".") {
            return host.lowercased()
        }
        return nil
    }

    static func extractMCPIdentifiers(
        toolName: String,
        commandPreview: String,
        explicitServer: String?,
        explicitTool: String?
    ) -> (server: String?, tool: String?) {
        let cleanServer = explicitServer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTool = explicitTool?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanServer, !cleanServer.isEmpty {
            return (cleanServer, (cleanTool?.isEmpty == false) ? cleanTool : nil)
        }

        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.lowercased().hasPrefix("mcp__") {
            let remainder = String(normalized.dropFirst("mcp__".count))
            if let sep = remainder.range(of: "__") {
                let server = String(remainder[..<sep.lowerBound])
                let tool = String(remainder[sep.upperBound...])
                return (server.isEmpty ? nil : server, tool.isEmpty ? nil : tool)
            }
            return (remainder.isEmpty ? nil : remainder, nil)
        }

        let preview = commandPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        if let slash = preview.firstIndex(of: "/"),
           !preview.hasPrefix("/"),
           !preview.contains("://"),
           !preview.contains(" ") {
            let server = String(preview[..<slash])
            let tool = String(preview[preview.index(after: slash)...])
            if !server.isEmpty && !tool.isEmpty {
                return (server, tool)
            }
        }

        return (nil, nil)
    }

    private static func projectJSONMatchesRoots(_ dict: [String: Any], roots: [String]) -> Bool {
        var containers: [[String: Any]] = [dict]
        if let project = dict["project"] as? [String: Any] {
            containers.append(project)
        }
        if let metadata = dict["metadata"] as? [String: Any] {
            containers.append(metadata)
        }

        var candidates: [String] = []
        for container in containers {
            for key in projectRootKeys {
                if let single = container[key] as? String {
                    let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        candidates.append(trimmed)
                    }
                } else if let list = container[key] as? [String] {
                    for entry in list {
                        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            candidates.append(trimmed)
                        }
                    }
                }
            }
        }

        guard !candidates.isEmpty else {
            return false
        }

        for candidate in candidates {
            guard candidate.hasPrefix("/") || candidate.hasPrefix("~") else {
                continue
            }
            let normalizedProjectRoot = normalizePath(candidate, relativeTo: nil)
            if normalizedProjectRoot == "/" {
                if roots.contains("/") {
                    return true
                }
                continue
            }
            let prefix = normalizedProjectRoot + "/"
            for root in roots where root == normalizedProjectRoot || root.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    private static func parseInternal(data: Data) -> (settings: AgyPermissionSettings, hasExplicitMode: Bool) {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            return (AgyPermissionSettings(), false)
        }
        return parseInternal(dict: dict)
    }

    private static func parseInternal(dict: [String: Any]) -> (settings: AgyPermissionSettings, hasExplicitMode: Bool) {
        var allow: [String] = []
        var ask: [String] = []
        var deny: [String] = []
        var mode: AgyPermissionMode = .defaultMode
        var hasExplicitMode = false
        var terminalSandboxEnabled: Bool?

        let userSettings = dict["userSettings"] as? [String: Any]
        let permissions = dict["permissions"] as? [String: Any]
        let userPermissions = userSettings?["permissions"] as? [String: Any]

        // Collect rule lists from top-level fallback, globalPermissionGrants, permissionGrants, userSettings.permissions, and permissions.
        appendRuleLists(from: dict, allow: &allow, ask: &ask, deny: &deny)
        appendPermissionGrants(dict["globalPermissionGrants"], allow: &allow, ask: &ask, deny: &deny)
        appendPermissionGrants(dict["permissionGrants"], allow: &allow, ask: &ask, deny: &deny)
        if let userSettings {
            appendPermissionGrants(userSettings["globalPermissionGrants"], allow: &allow, ask: &ask, deny: &deny)
            appendPermissionGrants(userSettings["permissionGrants"], allow: &allow, ask: &ask, deny: &deny)
        }
        if let userPermissions {
            appendRuleLists(from: userPermissions, allow: &allow, ask: &ask, deny: &deny)
        }
        if let permissions {
            appendRuleLists(from: permissions, allow: &allow, ask: &ask, deny: &deny)
        }

        // Resolve mode in specificity order: permissions > userSettings.permissions > userSettings > top-level.
        if let permissions, let parsed = parseMode(from: permissions, keys: ["defaultMode", "permissionMode", "approvalMode", "toolPermission", "mode"]) {
            mode = parsed
            hasExplicitMode = true
        }
        if !hasExplicitMode, let userPermissions,
           let parsed = parseMode(from: userPermissions, keys: ["defaultMode", "permissionMode", "approvalMode", "toolPermission", "mode"]) {
            mode = parsed
            hasExplicitMode = true
        }
        if !hasExplicitMode, let userSettings,
           let parsed = parseMode(from: userSettings, keys: ["permissionMode", "defaultMode", "approvalMode", "toolPermission", "mode"]) {
            mode = parsed
            hasExplicitMode = true
        }
        if !hasExplicitMode,
           let parsed = parseMode(from: dict, keys: ["permissionMode", "defaultMode", "approvalMode", "toolPermission", "mode"]) {
            mode = parsed
            hasExplicitMode = true
        }

        // Resolve terminalSandboxEnabled in specificity order: permissions > userSettings.permissions > userSettings > top-level.
        if let permissions, let parsed = parseSandboxEnabled(from: permissions) {
            terminalSandboxEnabled = parsed
        }
        if terminalSandboxEnabled == nil, let userPermissions, let parsed = parseSandboxEnabled(from: userPermissions) {
            terminalSandboxEnabled = parsed
        }
        if terminalSandboxEnabled == nil, let userSettings, let parsed = parseSandboxEnabled(from: userSettings) {
            terminalSandboxEnabled = parsed
        }
        if terminalSandboxEnabled == nil, let parsed = parseSandboxEnabled(from: dict) {
            terminalSandboxEnabled = parsed
        }

        return (
            AgyPermissionSettings(
                allow: allow,
                ask: ask,
                deny: deny,
                permissionMode: mode,
                terminalSandboxEnabled: terminalSandboxEnabled
            ),
            hasExplicitMode
        )
    }

    private static func appendRuleLists(
        from container: [String: Any],
        allow: inout [String],
        ask: inout [String],
        deny: inout [String]
    ) {
        if let list = container["allow"] as? [String] {
            appendUnique(list, into: &allow)
        }
        if let list = container["ask"] as? [String] {
            appendUnique(list, into: &ask)
        }
        if let list = container["deny"] as? [String] {
            appendUnique(list, into: &deny)
        }
    }

    private static func appendPermissionGrants(
        _ rawValue: Any?,
        allow: inout [String],
        ask: inout [String],
        deny: inout [String]
    ) {
        if let list = rawValue as? [String] {
            appendUnique(list, into: &allow)
        } else if let dict = rawValue as? [String: Any] {
            appendRuleLists(from: dict, allow: &allow, ask: &ask, deny: &deny)
            if let nestedList = dict["permissionGrants"] as? [String] {
                appendUnique(nestedList, into: &allow)
            } else if let nestedDict = dict["permissionGrants"] as? [String: Any] {
                appendRuleLists(from: nestedDict, allow: &allow, ask: &ask, deny: &deny)
            }
        }
    }

    private static func parseMode(from container: [String: Any], keys: [String]) -> AgyPermissionMode? {
        for key in keys {
            if let rawMode = container[key] as? String,
               !rawMode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return AgyPermissionMode.parse(rawMode)
            }
        }
        return nil
    }

    private static func parseSandboxEnabled(from container: [String: Any]) -> Bool? {
        for key in ["enableTerminalSandbox", "terminalSandbox", "sandbox"] {
            guard let rawValue = container[key] else { continue }
            if let boolValue = extractJSONBool(rawValue) {
                return boolValue
            }
            if let dict = rawValue as? [String: Any],
               let boolValue = extractJSONBool(dict["enabled"]) {
                return boolValue
            }
        }
        return nil
    }

    private static func extractJSONBool(_ value: Any?) -> Bool? {
        guard let value,
              let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    private static func appendUnique(_ source: [String], into target: inout [String]) {
        for raw in source {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !target.contains(trimmed) else { continue }
            target.append(trimmed)
        }
    }
}
