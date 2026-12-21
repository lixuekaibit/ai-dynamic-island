import Foundation

public struct SimilarApprovalRule: Hashable, Codable, Sendable {
    public var toolName: String
    public var commandPrefix: String?
    public var scopePath: String?
    public var mcpServer: String?
    public var urlHost: String?

    private enum CodingKeys: String, CodingKey {
        case toolName
        case commandPrefix
        case scopePath
        case mcpServer
        case urlHost
    }

    public init(
        toolName: String,
        commandPrefix: String? = nil,
        scopePath: String? = nil,
        mcpServer: String? = nil,
        urlHost: String? = nil
    ) {
        self.toolName = toolName
        self.commandPrefix = commandPrefix
        self.scopePath = scopePath
        self.mcpServer = mcpServer
        self.urlHost = urlHost
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.toolName = try container.decode(String.self, forKey: .toolName)
        self.commandPrefix = try container.decodeIfPresent(String.self, forKey: .commandPrefix)
        self.scopePath = try container.decodeIfPresent(String.self, forKey: .scopePath)
        self.mcpServer = try container.decodeIfPresent(String.self, forKey: .mcpServer)
        self.urlHost = try container.decodeIfPresent(String.self, forKey: .urlHost)
    }
}

public struct ApprovalPolicyEngine: Equatable, Sendable {
    public private(set) var rules: [SimilarApprovalRule]

    public init(rules: [SimilarApprovalRule] = []) {
        self.rules = rules
    }

    @discardableResult
    public mutating func addRule(for request: ApprovalRequest) -> SimilarApprovalRule {
        let tool = Self.normalizedToolName(request.toolName)
        let rule: SimilarApprovalRule

        if ApprovalRiskClassifier.isCommandTool(tool) {
            rule = SimilarApprovalRule(
                toolName: tool,
                commandPrefix: Self.normalizedCommandPrefix(for: request)
            )
        } else if ApprovalRiskClassifier.isFileWriteTool(tool)
            || ApprovalRiskClassifier.isFileReadTool(tool)
            || ApprovalRiskClassifier.isDestructiveTool(tool) {
            rule = SimilarApprovalRule(
                toolName: tool,
                scopePath: Self.normalizedScopeDirectory(for: request)
            )
        } else if ApprovalRiskClassifier.isMCPTool(tool) {
            let mcp = AgyPermissionSettings.extractMCPIdentifiers(
                toolName: request.toolName,
                commandPreview: request.commandPreview,
                explicitServer: nil,
                explicitTool: nil
            )
            rule = SimilarApprovalRule(
                toolName: tool,
                mcpServer: mcp.server?.lowercased()
            )
        } else if ApprovalRiskClassifier.isURLOrBrowserTool(tool) {
            rule = SimilarApprovalRule(
                toolName: tool,
                urlHost: AgyPermissionSettings.extractHost(from: request.commandPreview)
            )
        } else {
            rule = SimilarApprovalRule(toolName: tool)
        }

        if !rules.contains(rule) {
            rules.append(rule)
        }
        return rule
    }

    public func matches(_ request: ApprovalRequest) -> Bool {
        let tool = Self.normalizedToolName(request.toolName)
        let command = Self.normalizedCommandText(request.commandPreview)
        let targetPath = Self.normalizedTargetPath(for: request)
        let mcp = AgyPermissionSettings.extractMCPIdentifiers(
            toolName: request.toolName,
            commandPreview: request.commandPreview,
            explicitServer: nil,
            explicitTool: nil
        )
        let host = AgyPermissionSettings.extractHost(from: request.commandPreview)

        for rule in rules {
            let ruleTool = Self.normalizedToolName(rule.toolName)
            guard ruleTool == tool else { continue }

            if let rawPrefix = rule.commandPrefix {
                let prefix = Self.normalizedCommandText(rawPrefix)
                if prefix.isEmpty || command == prefix || command.hasPrefix(prefix + " ") {
                    return true
                }
                continue
            }

            if let scopePath = rule.scopePath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !scopePath.isEmpty {
                guard let targetPath else { continue }
                if targetPath == scopePath {
                    return true
                }
                let prefix = scopePath == "/" ? "/" : scopePath + "/"
                if targetPath.hasPrefix(prefix) {
                    return true
                }
                continue
            }

            if let ruleServer = rule.mcpServer?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !ruleServer.isEmpty {
                if mcp.server?.lowercased() == ruleServer {
                    return true
                }
                continue
            }

            if let ruleHost = rule.urlHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !ruleHost.isEmpty {
                if let host, host == ruleHost || host.hasSuffix("." + ruleHost) {
                    return true
                }
                continue
            }

            return true
        }
        return false
    }

    public func permissionOverrideToken(for request: ApprovalRequest) -> String {
        let tool = Self.normalizedToolName(request.toolName)
        if let prefix = Self.normalizedCommandPrefix(for: request) {
            return "command(\(prefix))"
        }
        if ApprovalRiskClassifier.isFileWriteTool(tool) || ApprovalRiskClassifier.isDestructiveTool(tool) {
            if let dir = Self.normalizedScopeDirectory(for: request) {
                let wildcard = dir == "/" ? "/*" : "\(dir)/*"
                return "write_file(\(wildcard))"
            }
        }
        if ApprovalRiskClassifier.isFileReadTool(tool) {
            if let dir = Self.normalizedScopeDirectory(for: request) {
                let wildcard = dir == "/" ? "/*" : "\(dir)/*"
                return "read_file(\(wildcard))"
            }
        }
        if ApprovalRiskClassifier.isMCPTool(tool) {
            let mcp = AgyPermissionSettings.extractMCPIdentifiers(
                toolName: request.toolName,
                commandPreview: request.commandPreview,
                explicitServer: nil,
                explicitTool: nil
            )
            if let server = mcp.server, !server.isEmpty {
                return "mcp(\(server)/*)"
            }
            return "mcp(*)"
        }
        if ApprovalRiskClassifier.isURLOrBrowserTool(tool) {
            if let host = AgyPermissionSettings.extractHost(from: request.commandPreview) {
                return "read_url(\(host))"
            }
        }
        return "tool(\(tool))"
    }

    public func exactPermissionOverrideToken(for request: ApprovalRequest) -> String? {
        let tool = Self.normalizedToolName(request.toolName)
        if ApprovalRiskClassifier.isCommandTool(tool) {
            let trimmed = request.commandPreview
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            return trimmed.isEmpty ? nil : "command(\(trimmed))"
        }
        if ApprovalRiskClassifier.isFileWriteTool(tool) || ApprovalRiskClassifier.isDestructiveTool(tool) {
            if let targetPath = Self.normalizedTargetPath(for: request) {
                return "write_file(\(targetPath))"
            }
            return nil
        }
        if ApprovalRiskClassifier.isFileReadTool(tool) {
            if let targetPath = Self.normalizedTargetPath(for: request) {
                return "read_file(\(targetPath))"
            }
            return nil
        }
        if ApprovalRiskClassifier.isMCPTool(tool) {
            let mcp = AgyPermissionSettings.extractMCPIdentifiers(
                toolName: request.toolName,
                commandPreview: request.commandPreview,
                explicitServer: nil,
                explicitTool: nil
            )
            if let server = mcp.server, let mcpTool = mcp.tool {
                return "mcp(\(server)/\(mcpTool))"
            }
            if let server = mcp.server {
                return "mcp(\(server)/*)"
            }
            return nil
        }
        if ApprovalRiskClassifier.isURLOrBrowserTool(tool) {
            if let host = AgyPermissionSettings.extractHost(from: request.commandPreview) {
                return "read_url(\(host))"
            }
            return nil
        }
        return nil
    }

    public static func normalizedCommandPrefix(for request: ApprovalRequest) -> String? {
        guard ApprovalRiskClassifier.isCommandTool(request.toolName) else {
            return nil
        }
        let tokens = Self.normalizedCommandText(request.commandPreview)
            .split(separator: " ")
            .map(String.init)
        guard let first = tokens.first else {
            return nil
        }
        if tokens.count >= 2 && isSubcommandToken(tokens[1]) {
            return "\(first) \(tokens[1])"
        }
        return first
    }

    private static func normalizedTargetPath(for request: ApprovalRequest) -> String? {
        let trimmed = request.commandPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("{"),
              !trimmed.contains("://") else {
            return nil
        }
        return AgyPermissionSettings.normalizePath(trimmed, relativeTo: request.workingDirectory)
    }

    private static func normalizedScopeDirectory(for request: ApprovalRequest) -> String? {
        guard let targetPath = normalizedTargetPath(for: request) else {
            return nil
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: targetPath, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return targetPath
        }
        let url = URL(fileURLWithPath: targetPath)
        let parent = url.deletingLastPathComponent().path
        return parent.isEmpty ? targetPath : parent
    }

    private static func normalizedToolName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedCommandText(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace })
            .map { $0.lowercased() }
            .joined(separator: " ")
    }

    private static func isSubcommandToken(_ token: String) -> Bool {
        guard !token.isEmpty, !token.hasPrefix("-") else {
            return false
        }
        let disallowedCharacters = CharacterSet(charactersIn: "/.:=")
        return token.rangeOfCharacter(from: disallowedCharacters) == nil
    }
}
