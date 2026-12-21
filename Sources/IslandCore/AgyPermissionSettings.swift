import Foundation

public enum AgyPermissionMode: String, Hashable, Codable, Sendable {
    case defaultMode = "default"
    case acceptEdits = "accept-edits"
    case auto = "auto"
    case plan = "plan"
    case unknown

    static func parse(_ raw: String) -> AgyPermissionMode {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "default":
            return .defaultMode
        case "accept-edits", "acceptedits", "accept_edits":
            return .acceptEdits
        case "auto":
            return .auto
        case "plan":
            return .plan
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

    public var allow: [String]
    public var ask: [String]
    public var deny: [String]
    public var permissionMode: AgyPermissionMode

    public init(
        allow: [String] = [],
        ask: [String] = [],
        deny: [String] = [],
        permissionMode: AgyPermissionMode = .defaultMode
    ) {
        self.allow = allow
        self.ask = ask
        self.deny = deny
        self.permissionMode = permissionMode
    }

    public static func parse(data: Data) -> AgyPermissionSettings {
        parseInternal(data: data).settings
    }

    public static func loadMerged(
        globalURL: URL? = defaultGlobalSettingsURL,
        workspacePaths: [String] = [],
        cwd: String? = nil
    ) -> AgyPermissionSettings {
        var allow: [String] = []
        var ask: [String] = []
        var deny: [String] = []
        var resolvedMode: AgyPermissionMode = .defaultMode

        var candidateURLs: [URL] = []
        if let globalURL {
            candidateURLs.append(globalURL)
        }

        var seenRoots = Set<String>()
        var rawRoots = workspacePaths
        if let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawRoots.append(cwd)
        }

        for rawRoot in rawRoots {
            let trimmed = rawRoot.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let standardized = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
                .standardizedFileURL
                .path
            guard seenRoots.insert(standardized).inserted else { continue }
            let rootURL = URL(fileURLWithPath: standardized, isDirectory: true)
            candidateURLs.append(rootURL.appendingPathComponent(".gemini/settings.json", isDirectory: false))
            candidateURLs.append(rootURL.appendingPathComponent(".agents/settings.json", isDirectory: false))
        }

        for url in candidateURLs {
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url) else {
                continue
            }
            let parsed = parseInternal(data: data)
            appendUnique(parsed.settings.allow, into: &allow)
            appendUnique(parsed.settings.ask, into: &ask)
            appendUnique(parsed.settings.deny, into: &deny)
            if parsed.hasExplicitMode {
                resolvedMode = parsed.settings.permissionMode
            }
        }

        return AgyPermissionSettings(
            allow: allow,
            ask: ask,
            deny: deny,
            permissionMode: resolvedMode
        )
    }

    public func evaluate(
        toolName: String,
        commandPreview: String,
        targetPath: String? = nil,
        targetURL: String? = nil,
        mcpServer: String? = nil,
        mcpTool: String? = nil,
        workspacePaths: [String] = [],
        cwd: String? = nil
    ) -> AgyPermissionRuleVerdict {
        let context = MatchContext(
            toolName: toolName,
            commandPreview: commandPreview,
            targetPath: targetPath,
            targetURL: targetURL,
            mcpServer: mcpServer,
            mcpTool: mcpTool,
            workspacePaths: workspacePaths,
            cwd: cwd
        )

        if deny.contains(where: { matchesRule($0, context: context, listKind: .deny) }) {
            return .deny
        }
        if ask.contains(where: { matchesRule($0, context: context, listKind: .ask) }) {
            return .ask
        }
        if allow.contains(where: { matchesRule($0, context: context, listKind: .allow) }) {
            return .allow
        }
        return .unspecified
    }

    private enum RuleListKind {
        case allow
        case ask
        case deny
    }

    private struct MatchContext {
        let normalizedTool: String
        let normalizedCommand: String
        let resolvedPath: String?
        let host: String?
        let mcpServer: String?
        let mcpTool: String?
        let baseRoot: String?

        init(
            toolName: String,
            commandPreview: String,
            targetPath: String?,
            targetURL: String?,
            mcpServer: String?,
            mcpTool: String?,
            workspacePaths: [String],
            cwd: String?
        ) {
            self.normalizedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.normalizedCommand = commandPreview
                .split(whereSeparator: { $0.isWhitespace })
                .map { $0.lowercased() }
                .joined(separator: " ")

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

    private func matchesRule(_ rawRule: String, context: MatchContext, listKind: RuleListKind) -> Bool {
        guard let parsed = parseRule(rawRule) else {
            return false
        }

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
            return Self.matchesCommandTarget(parsed.target, command: context.normalizedCommand)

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
        let action = String(trimmed[..<openIdx])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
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

    private static func matchesPathTarget(_ rawPattern: String, path: String, baseRoot: String?) -> Bool {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if pattern == "*" || pattern == "**" {
            return true
        }

        if pattern.hasSuffix("/*") {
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
            return matchesGlob(anchored, value: path)
        }

        let normalizedPattern = normalizePath(pattern, relativeTo: baseRoot)
        if path == normalizedPattern {
            return true
        }
        let prefix = normalizedPattern == "/" ? "/" : normalizedPattern + "/"
        return path.hasPrefix(prefix)
    }

    private static func matchesCommandTarget(_ rawPattern: String, command: String) -> Bool {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if pattern == "*" {
            return true
        }
        if pattern.lowercased().hasPrefix("regex:") {
            let regexPattern = String(pattern.dropFirst("regex:".count))
            guard !regexPattern.isEmpty else { return false }
            return command.range(of: regexPattern, options: [.regularExpression, .caseInsensitive]) != nil
        }

        let normalizedPattern = pattern
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.lowercased() }
            .joined(separator: " ")
        guard !normalizedPattern.isEmpty else { return false }

        if normalizedPattern.contains("*") {
            return matchesGlob(normalizedPattern, value: command)
        }
        return command == normalizedPattern || command.hasPrefix(normalizedPattern + " ")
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
            return URL(fileURLWithPath: expanded)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
        }
        if let baseRoot, !baseRoot.isEmpty {
            let expandedRoot = (baseRoot as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expandedRoot, isDirectory: true)
                .appendingPathComponent(expanded)
                .standardizedFileURL
                .resolvingSymlinksInPath()
                .path
        }
        return URL(fileURLWithPath: expanded)
            .standardizedFileURL
            .path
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

    private static func parseInternal(data: Data) -> (settings: AgyPermissionSettings, hasExplicitMode: Bool) {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            return (AgyPermissionSettings(), false)
        }

        var allow: [String] = []
        var ask: [String] = []
        var deny: [String] = []
        var mode: AgyPermissionMode = .defaultMode
        var hasExplicitMode = false

        if let permissions = dict["permissions"] as? [String: Any] {
            if let list = permissions["allow"] as? [String] {
                appendUnique(list, into: &allow)
            }
            if let list = permissions["ask"] as? [String] {
                appendUnique(list, into: &ask)
            }
            if let list = permissions["deny"] as? [String] {
                appendUnique(list, into: &deny)
            }
            for key in ["defaultMode", "permissionMode", "mode"] {
                if let rawMode = permissions[key] as? String, !rawMode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    mode = AgyPermissionMode.parse(rawMode)
                    hasExplicitMode = true
                    break
                }
            }
        }

        if !hasExplicitMode {
            for key in ["permissionMode", "defaultMode"] {
                if let rawMode = dict[key] as? String, !rawMode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    mode = AgyPermissionMode.parse(rawMode)
                    hasExplicitMode = true
                    break
                }
            }
        }

        return (
            AgyPermissionSettings(
                allow: allow,
                ask: ask,
                deny: deny,
                permissionMode: mode
            ),
            hasExplicitMode
        )
    }

    private static func appendUnique(_ source: [String], into target: inout [String]) {
        for raw in source {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !target.contains(trimmed) else { continue }
            target.append(trimmed)
        }
    }
}
